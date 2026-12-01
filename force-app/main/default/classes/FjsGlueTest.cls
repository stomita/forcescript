/**
 * Runs one realistic glue process end to end.
 * The host queries accounts and opportunities and passes them in; the script aggregates them, builds the records
 * to update, and saves them through an external function.
 */
@IsTest
private class FjsGlueTest {
    private static final String SCRIPT =
        '// For each account, aggregate the opportunities won in the given year by month, and update the annual revenue and rating of the account\n' +
        'const updates = []\n' +
        'const summary = []\n' +
        'for (const acc of accounts) {\n' +
        '  const won = acc.Opportunities.filter(o => o.IsWon && o.CloseDate.year === year)\n' +
        '  const byMonth = new Map()\n' +
        '  for (const o of won) {\n' +
        '    const month = String(o.CloseDate).slice(0, 7)\n' +
        '    byMonth.set(month, (byMonth.get(month) ?? 0) + (o.Amount ?? 0))\n' +
        '  }\n' +
        '  const total = won.reduce((sum, o) => sum + (o.Amount ?? 0), 0)\n' +
        '  const latest = won.length > 0 ? won.map(o => o.CloseDate).sort((a, b) => a < b ? 1 : -1)[0] : null\n' +
        '  updates.push(new SObject.Account({ Id: acc.Id, AnnualRevenue: total, Rating: total >= threshold ? "Hot" : "Warm" }))\n' +
        '  summary.push({ name: acc.Name, total, deals: won.length, latest, byMonth })\n' +
        '}\n' +
        'try {\n' +
        '  const saved = saveAccounts(updates)\n' +
        '  return { ok: true, saved, summary }\n' +
        '} catch (e) {\n' +
        '  if (e.name === "ValidationError") {\n' +
        '    return { ok: false, message: e.message, count: e.count, summary }\n' +
        '  }\n' +
        '  throw e\n' +
        '}';

    @TestSetup
    static void setup() {
        List<Account> accs = new List<Account>{ new Account(Name = 'Acme'), new Account(Name = 'Globex'), new Account(Name = 'Initech') };
        insert accs;
        insert new List<Opportunity>{
            opp(accs[0], 'Closed Won', Date.newInstance(2026, 3, 10), 60000),
            opp(accs[0], 'Closed Won', Date.newInstance(2026, 3, 25), 30000),
            opp(accs[0], 'Closed Won', Date.newInstance(2026, 7, 1), 20000),
            opp(accs[0], 'Closed Lost', Date.newInstance(2026, 8, 1), 99999),
            opp(accs[0], 'Closed Won', Date.newInstance(2025, 12, 31), 50000),
            opp(accs[1], 'Closed Won', Date.newInstance(2026, 5, 5), null),
            opp(accs[1], 'Prospecting', Date.newInstance(2026, 6, 1), 10000)
        };
    }

    private static Opportunity opp(Account a, String stage, Date closeDate, Decimal amount) {
        return new Opportunity(AccountId = a.Id, Name = a.Name + ' ' + closeDate, StageName = stage, CloseDate = closeDate, Amount = amount);
    }

    private static List<Account> accounts() {
        return [
            SELECT Id, Name, (SELECT Id, IsWon, CloseDate, Amount FROM Opportunities ORDER BY CloseDate)
            FROM Account
            ORDER BY Name
        ];
    }

    /** An external function: throws a business error if any account has no rating, otherwise saves and returns the count. */
    private class SaveAccounts implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('records', FjsType.SOBJECT_LIST, 'Account').returns(FjsType.DECIMAL_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            List<Account> recs = (List<Account>) args[0];
            Integer hot = 0;
            for (Account a : recs) {
                if (a.Rating == 'Hot') {
                    hot++;
                }
            }
            if (hot > 1) {
                throw FjsBusinessException.create('ValidationError', 'At most one account can be rated Hot').detail('count', hot);
            }
            update recs;
            return recs.size();
        }
    }

    private static Object runGlue(Decimal threshold) {
        return new FjsRuntime()
            .register('saveAccounts', new SaveAccounts())
            .run(SCRIPT, new Map<String, Object>{ 'accounts' => accounts(), 'year' => 2026, 'threshold' => threshold });
    }

    @IsTest
    static void aggregatesAndSaves() {
        Map<String, Object> r = (Map<String, Object>) runGlue(100000);
        System.assertEquals(true, r.get('ok'));
        System.assertEquals(3, r.get('saved'));
        List<Object> summary = (List<Object>) r.get('summary');
        Map<String, Object> acme = (Map<String, Object>) summary[0];
        System.assertEquals('Acme', acme.get('name'));
        System.assertEquals(110000, (Decimal) acme.get('total'));
        System.assertEquals(3, acme.get('deals'));
        System.assertEquals(Date.newInstance(2026, 7, 1), acme.get('latest'));
        Map<String, Object> byMonth = (Map<String, Object>) acme.get('byMonth');
        System.assertEquals(new Set<String>{ '2026-03', '2026-07' }, byMonth.keySet());
        System.assertEquals(90000, (Decimal) byMonth.get('2026-03'));
        Map<String, Object> globex = (Map<String, Object>) summary[1];
        System.assertEquals(0, (Decimal) globex.get('total'), 'Opportunities with an empty Amount count as 0');
        Map<String, Object> initech = (Map<String, Object>) summary[2];
        System.assertEquals(0, initech.get('deals'), 'An account with no opportunities is handled as an empty array');
        System.assertEquals(null, initech.get('latest'));

        Map<String, Account> saved = new Map<String, Account>();
        for (Account a : [SELECT Name, AnnualRevenue, Rating FROM Account]) {
            saved.put(a.Name, a);
        }
        System.assertEquals(110000, saved.get('Acme').AnnualRevenue);
        System.assertEquals('Hot', saved.get('Acme').Rating);
        System.assertEquals('Warm', saved.get('Initech').Rating);
    }

    @IsTest
    static void catchesBusinessErrors() {
        Map<String, Object> r = (Map<String, Object>) runGlue(0);
        System.assertEquals(false, r.get('ok'));
        System.assertEquals('At most one account can be rated Hot', r.get('message'));
        System.assertEquals(3, r.get('count'));
        System.assertEquals(0, [SELECT COUNT() FROM Account WHERE Rating != null], 'Nothing was saved');
    }

    @IsTest
    static void reportsScriptBugsWithLocation() {
        // The mistake of using a field that was not queried: StageName was not queried, so it is undefined and has no methods
        String buggy = 'const names = accounts.flatMap(a => a.Opportunities)\n' + '  .map(o => o.StageName.toUpperCase())\n' + 'return names';
        try {
            new FjsRuntime().run(buggy, new Map<String, Object>{ 'accounts' => accounts() });
            System.assert(false, 'Expected an error');
        } catch (FjsException e) {
            System.assertEquals('TypeError', e.errorKind);
            System.assertEquals(2, e.line);
            System.debug(e.formatStack());
            System.assert(!e.stackTrace.isEmpty(), e.formatStack());
        }
    }
}
