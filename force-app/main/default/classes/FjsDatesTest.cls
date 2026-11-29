@IsTest
private class FjsDatesTest {
    private static Object run(String src, Map<String, Object> inputs) {
        return new FjsRuntime().run(src, inputs);
    }

    private static Object run(String src) {
        return run(src, null);
    }

    private static String errorOf(String src, Map<String, Object> inputs) {
        try {
            run(src, inputs);
        } catch (FjsException e) {
            return e.errorKind + ': ' + e.getMessage();
        }
        return null;
    }

    private static Map<String, Object> sample() {
        return new Map<String, Object>{
            'd' => Date.newInstance(2026, 11, 29),
            'd2' => Date.newInstance(2026, 11, 29),
            'dt' => Datetime.newInstanceGmt(2026, 11, 29, 15, 4, 5),
            't' => Time.newInstance(9, 4, 5, 6)
        };
    }

    @IsTest
    static void convertsToStringsAndJson() {
        List<Object> r = (List<Object>) run(
            'return [String(d), `${dt}`, "at " + t, JSON.stringify({ d, dt, t }), typeof d, ' +
            'd instanceof Date, d instanceof Datetime, dt instanceof Datetime, dt instanceof Date, t instanceof Time]',
            sample()
        );
        System.assertEquals('2026-11-29', r[0]);
        System.assertEquals('2026-11-29T15:04:05.000Z', r[1]);
        System.assertEquals('at 09:04:05.006', r[2]);
        System.assertEquals('{"d":"2026-11-29","dt":"2026-11-29T15:04:05.000Z","t":"09:04:05.006"}', r[3]);
        System.assertEquals(new List<Object>{ 'object', true, false, true, false, true }, new List<Object>{ r[4], r[5], r[6], r[7], r[8], r[9] });
    }

    @IsTest
    static void comparesByValue() {
        List<Object> r = (List<Object>) run(
            'return [d === d2, d == d2, d !== d2, d === "2026-11-29", d === dt, d < d.addDays(1), dt > dt.addSeconds(-1), ' +
            't < Time.of(10, 0), [d].includes(d2), [d].indexOf(d2), ' +
            'Datetime.parse("2026-11-30T00:04:05+09:00") === dt]',
            sample()
        );
        System.assertEquals(new List<Object>{ true, true, false, false, false, true, true, true, true, 0, true }, r);
        System.assert(errorOf('return d < dt', sample()).startsWith('TypeError'));
        System.assert(errorOf('return d < "2026-12-01"', sample()).startsWith('TypeError'));
        System.assert(errorOf('return d + 1', sample()).startsWith('TypeError'));
        System.assert(errorOf('return dt - dt', sample()).startsWith('TypeError'));
    }

    @IsTest
    static void groupsInMapsAndSets() {
        List<Object> r = (List<Object>) run(
            'const s = new Set([d, d2, "2026-11-29", dt, Datetime.parse("2026-11-29T15:04:05.000Z")])\n' +
            'const m = new Map()\n' +
            'for (const x of [d, d2, d.addDays(1)]) m.set(x, (m.get(x) ?? 0) + 1)\n' +
            'return [s.size, m.size, m.get(Date.of(2026, 11, 29)), [...m.keys()].map(String)]',
            sample()
        );
        System.assertEquals(3, r[0], 'The same date and the same instant are one key; a string is a different key');
        System.assertEquals(2, r[1]);
        System.assertEquals(2, r[2]);
        System.assertEquals(new List<Object>{ '2026-11-29', '2026-11-30' }, r[3]);
    }

    @IsTest
    static void readsPartsAndCalculates() {
        List<Object> r = (List<Object>) run(
            'const jan31 = Date.of(2026, 1, 31)\n' +
            'return [d.year, d.month, d.day, String(jan31.addMonths(1)), String(d.addYears(1)), d.daysBetween(Date.of(2026, 12, 25)), ' +
            't.hour, t.minute, t.second, t.millisecond, String(dt.addHours(10)), String(dt.toDate("Asia/Tokyo")), ' +
            'String(dt.toDate("UTC")), dt.toDate() instanceof Date, d.toDate, "year" in d, Date.today() instanceof Date, ' +
            'Datetime.now() instanceof Datetime]',
            sample()
        );
        System.assertEquals(new List<Object>{ 2026, 11, 29, '2026-02-28', '2027-11-29', 26 }, new List<Object>{ r[0], r[1], r[2], r[3], r[4], r[5] });
        System.assertEquals(new List<Object>{ 9, 4, 5, 6 }, new List<Object>{ r[6], r[7], r[8], r[9] });
        System.assertEquals('2026-11-30T01:04:05.000Z', r[10]);
        System.assertEquals('2026-11-30', r[11]);
        System.assertEquals('2026-11-29', r[12]);
        System.assertEquals(true, r[13]);
        System.assertEquals(null, r[14], 'Date has no toDate');
        System.assertEquals(new List<Object>{ true, true, true }, new List<Object>{ r[15], r[16], r[17] });
    }

    @IsTest
    static void parsesStrictly() {
        List<Object> r = (List<Object>) run(
            'return [String(Date.parse("2028-02-29")), String(Datetime.parse("2026-11-29T03:00Z")), ' +
            'String(Datetime.parse("2026-11-29T03:00:00.5-05:30")), String(Time.parse("09:00")), String(Time.of(23, 59, 59, 999))]'
        );
        System.assertEquals(
            new List<Object>{ '2028-02-29', '2026-11-29T03:00:00.000Z', '2026-11-29T08:30:00.500Z', '09:00:00.000', '23:59:59.999' },
            r
        );
        for (String bad : new List<String>{
            'Date.parse("2026-02-30")', 'Date.parse("2026-11-29T00:00:00Z")', 'Date.parse("2026/11/29")',
            'Datetime.parse("2026-11-29T03:00:00")', 'Datetime.parse("2026-11-29")', 'Time.parse("24:00")',
            'Date.of(2026, 13, 1)', 'dt.toDate("asia/tokyo")'
        }) {
            String e = errorOf('return ' + bad, sample());
            System.assert(e != null && e.startsWith('RangeError'), bad + ' → ' + e);
        }
    }

    @IsTest
    static void guidesScriptsWrittenForStrings() {
        System.assert(errorOf('return d.slice(0, 7)', sample()).contains('String(d).slice'));
        System.assert(errorOf('return new Date()', null).contains('Date.today()'));
        System.assert(errorOf('return Date()', null).contains('Date.today()'));
        System.assertEquals('2026-11', run('return String(d).slice(0, 7)', sample()));
        System.assert(errorOf('d.year = 2020', sample()).startsWith('TypeError'));
    }

    @IsTest
    static void writesRecordFields() {
        Opportunity o = (Opportunity) run(
            'return new SObject.Opportunity({ Name: "x", StageName: "Prospecting", CloseDate: "2026-12-01" })'
        );
        System.assertEquals(Date.newInstance(2026, 12, 1), o.CloseDate);
        Opportunity o2 = (Opportunity) run('return new SObject.Opportunity({ CloseDate: d.addDays(2) })', sample());
        System.assertEquals(Date.newInstance(2026, 12, 1), o2.CloseDate);
        Task tk = (Task) run('return new SObject.Task({ ReminderDateTime: "2026-11-29T12:00:00+09:00" })');
        System.assertEquals(Datetime.newInstanceGmt(2026, 11, 29, 3, 0, 0), tk.ReminderDateTime);
        System.assert(errorOf('return new SObject.Opportunity({ CloseDate: dt })', sample()).startsWith('TypeError'));
        System.assert(errorOf('return new SObject.Task({ ReminderDateTime: d })', sample()).startsWith('TypeError'));
        System.assert(errorOf('return new SObject.Opportunity({ CloseDate: "2026-02-30" })', null).startsWith('TypeError'));
    }

    private class NextBusinessDay implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('day', FjsKind.DATE_VALUE).returns(FjsKind.DATE_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return ((Date) args[0]).addDays(1);
        }
    }

    private class BadReturn implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().returns(FjsKind.DATETIME_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return Date.today();
        }
    }

    @IsTest
    static void passesDatesToExternalFunctions() {
        FjsRuntime rt = new FjsRuntime().register('nextDay', new NextBusinessDay()).register('bad', new BadReturn());
        System.assertEquals(Date.newInstance(2026, 11, 30), rt.run('return nextDay(d)', sample()));
        try {
            rt.run('return nextDay(dt)', sample());
            System.assert(false);
        } catch (FjsException e) {
            System.assertEquals('TypeError', e.errorKind);
        }
        try {
            rt.run('return nextDay("2026-11-29")', sample());
            System.assert(false);
        } catch (FjsException e) {
            System.assertEquals('TypeError', e.errorKind);
        }
        try {
            rt.run('return bad()', null);
            System.assert(false);
        } catch (FjsException e) {
            System.assertEquals('HostContractViolation', e.errorKind, 'A Date is not accepted as a Datetime return value');
        }
        Map<String, Object> out = (Map<String, Object>) rt.run('return { d, t }', sample());
        System.assertEquals(Date.newInstance(2026, 11, 29), out.get('d'));
        System.assertEquals(Time.newInstance(9, 4, 5, 6), out.get('t'));
    }
}
