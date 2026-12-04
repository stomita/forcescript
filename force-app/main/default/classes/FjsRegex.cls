/**
 * Regular expressions with a bounded cost, on top of Apex Pattern and Matcher.
 *
 * Apex stops a transaction with an uncatchable LimitException ("Regex too complicated") when one Matcher reads
 * its input more than 1,000,000 times. This class never lets that happen, whatever the pattern and the input:
 * - The pattern is parsed here (JavaScript syntax, without the u flag) and limited to forms whose worst case
 *   can be computed: no backreferences, no lookaround, and a repeated part must match in only one way.
 * - A greedy quantifier is made possessive when what follows it cannot start with a character it consumes, which
 *   does not change the result and removes backtracking.
 * - Before each call to Apex, the worst case number of reads is computed from the pattern and the input length.
 *   The work is split across new Matcher objects so that no single Matcher reaches the limit, and an attempt that
 *   could reach it by itself is refused with a catchable error instead.
 * The pattern is translated into Java syntax with the JavaScript meaning ($ only at the end, . excluding the
 * JavaScript line terminators, \s, \w, \d and \b with the JavaScript definitions).
 *
 * This class does not depend on the rest of ForceScript. Quota checks go through the Meter interface.
 */
public with sharing class FjsRegex {
    /** A pattern that cannot be used (kind 'SyntaxError') or an input it cannot safely match (kind 'RangeError'). */
    public class RegexException extends Exception {
        public String kind;
    }

    /** Called with the amount of work done, so that the caller can check its quota. */
    public interface Meter {
        void step(Integer n);
    }

    public static Meter meter;

    // The most reads one Matcher may do (Apex stops at 1,000,000; a margin of 4 times)
    public static final Long READ_LIMIT = 250000;
    // The most reads (by the worst case estimates) of one search across all its Matchers. Searching without ^ can
    // take time proportional to the square of the input length; beyond this it stops with a RangeError
    public static final Long SEARCH_LIMIT = 50000000;
    public static final Integer MAX_PATTERN_LENGTH = 1000;
    private static final Integer FINDER_CHUNK = 125000;
    public static final Integer MAX_REPEAT = 1000;
    // The most quantifiers that cannot be made possessive (each multiplies the worst case by the input length)
    public static final Integer MAX_AMBIGUOUS = 2;

    // ---- Character sets (sorted, merged ranges of UTF-16 code units) ----

    private static final List<Integer> DIGIT = new List<Integer>{ 48, 57 };
    private static final List<Integer> WORD = new List<Integer>{ 48, 57, 65, 90, 95, 95, 97, 122 };
    private static final List<Integer> SPACE = new List<Integer>{
        9, 13, 32, 32, 160, 160, 5760, 5760, 8192, 8202, 8232, 8233, 8239, 8239, 8287, 8287, 12288, 12288, 65279, 65279
    };
    private static final List<Integer> LINE_TERMINATORS = new List<Integer>{ 10, 10, 13, 13, 8232, 8233 };
    private static final List<Integer> ALL = new List<Integer>{ 0, 65535 };

    private static List<Integer> normalize(List<Integer> r) {
        List<List<Integer>> pairs = new List<List<Integer>>();
        for (Integer i = 0; i < r.size(); i += 2) {
            pairs.add(new List<Integer>{ r[i], r[i + 1] });
        }
        // Insertion sort by the lower end (sets are small)
        for (Integer i = 1; i < pairs.size(); i++) {
            List<Integer> x = pairs[i];
            Integer j = i - 1;
            while (j >= 0 && pairs[j][0] > x[0]) {
                pairs[j + 1] = pairs[j];
                j--;
            }
            pairs[j + 1] = x;
        }
        List<Integer> out = new List<Integer>();
        for (List<Integer> p : pairs) {
            Integer n = out.size();
            if (n > 0 && p[0] <= out[n - 1] + 1) {
                out[n - 1] = Math.max(out[n - 1], p[1]);
            } else {
                out.add(p[0]);
                out.add(p[1]);
            }
        }
        return out;
    }

    private static List<Integer> unionOf(List<Integer> a, List<Integer> b) {
        List<Integer> r = new List<Integer>(a);
        r.addAll(b);
        return normalize(r);
    }

    private static List<Integer> complementOf(List<Integer> a) {
        List<Integer> out = new List<Integer>();
        Integer next = 0;
        for (Integer i = 0; i < a.size(); i += 2) {
            if (a[i] > next) {
                out.add(next);
                out.add(a[i] - 1);
            }
            next = a[i + 1] + 1;
        }
        if (next <= 65535) {
            out.add(next);
            out.add(65535);
        }
        return out;
    }

    private static Boolean overlaps(List<Integer> a, List<Integer> b) {
        Integer i = 0;
        Integer j = 0;
        while (i < a.size() && j < b.size()) {
            if (a[i + 1] < b[j]) {
                i += 2;
            } else if (b[j + 1] < a[i]) {
                j += 2;
            } else {
                return true;
            }
        }
        return false;
    }

    private static Boolean containsChar(List<Integer> a, Integer c) {
        for (Integer i = 0; i < a.size(); i += 2) {
            if (c >= a[i] && c <= a[i + 1]) {
                return true;
            }
        }
        return false;
    }

    /**
     * The characters a set can match when case is ignored, made larger rather than smaller where unsure: ASCII
     * letters get their other case, and any character from U+0080 up stands for all of them. Used only for the
     * analysis, where a larger set is the safe side.
     */
    private static List<Integer> caseClosure(List<Integer> a) {
        List<Integer> r = new List<Integer>(a);
        for (Integer i = 0; i < a.size(); i += 2) {
            Integer lo = Math.max(a[i], 65);
            Integer hi = Math.min(a[i + 1], 90);
            if (lo <= hi) {
                r.add(lo + 32);
                r.add(hi + 32);
            }
            lo = Math.max(a[i], 97);
            hi = Math.min(a[i + 1], 122);
            if (lo <= hi) {
                r.add(lo - 32);
                r.add(hi - 32);
            }
            if (a[i + 1] >= 128) {
                // Unicode case folding also maps U+017F to s and U+212A to k
                r.addAll(new List<Integer>{ 128, 65535, 75, 75, 83, 83, 107, 107, 115, 115 });
            }
        }
        List<Integer> n = normalize(r);
        if (containsChar(n, 75) || containsChar(n, 83) || containsChar(n, 107) || containsChar(n, 115)) {
            n = unionOf(n, new List<Integer>{ 383, 383, 8490, 8490 });
        }
        return n;
    }

    // ---- Syntax tree ----

    private static final Integer N_SET = 1, N_BOL = 2, N_EOL = 3, N_WORDB = 4, N_NWORDB = 5, N_GROUP = 6,
        N_ALT = 7, N_SEQ = 8, N_REPEAT = 9;

    private class Node {
        Integer kind;
        List<Integer> chars; // N_SET
        Integer capture = 0; // N_GROUP: the group number, or 0 for (?:...)
        List<Node> items = new List<Node>(); // N_ALT, N_SEQ; N_GROUP and N_REPEAT keep their child in items[0]
        Integer min;
        Integer max; // -1: no upper limit
        Boolean lazy = false;
        Boolean possessive = false;
        // Analysis
        Boolean nullable;
        List<Integer> first;
        Boolean deterministic;
    }

    private Node newNode(Integer kind) {
        Node n = new Node();
        n.kind = kind;
        return n;
    }

    // ---- Public values ----

    public String source;
    public String flags;
    public Boolean isGlobal = false;
    public Boolean ignoreCase = false;
    public Boolean multiline = false;
    public Boolean dotAll = false;
    public Integer groupCount = 0;
    // The Java pattern given to Apex
    public String javaPattern;

    private Pattern compiled;
    // Finds the next position where a match can start (a character of the first set)
    private Pattern firstFinder;
    private Matcher finder;
    private String finderInput;
    private Long finderSpent = 0;
    private Node root;
    private Boolean anchoredStart = false;
    private Boolean rootNullable;
    // Cost model: the worst case reads of one attempt is paths(n) * positions(n) * width, where positions(n) is
    // n + 1, or less when the pattern can only match a limited number of characters
    private Integer ambiguous = 0;
    private Long boundedChoices = 1;
    private Integer width = 1;
    // The most characters one match can span, or -1 if there is no limit
    private Integer maxSpan = -1;

    private Matcher matcher;
    private String matcherInput;
    private Long spent = 0;

    // Parser state
    private String src;
    private Integer pos;

    private static Map<String, FjsRegex> cache = new Map<String, FjsRegex>();

    public class Match {
        public Integer startIndex;
        public Integer endIndex;
        // groups[0] is the whole match; an unmatched group is null
        public List<String> groups = new List<String>();
    }

    private FjsRegex() {
    }

    /** Compiles a pattern with JavaScript syntax and flags (g, i, m, s). Throws RegexException ('SyntaxError'). */
    public static FjsRegex compile(String source, String flags) {
        if (flags == null) {
            flags = '';
        }
        String key = flags + '/' + source;
        FjsRegex cached = cache.get(key);
        if (cached != null) {
            return cached;
        }
        FjsRegex re = new FjsRegex();
        re.source = source;
        re.flags = flags;
        re.parseFlags(flags);
        re.build();
        if (cache.size() < 200) {
            cache.put(key, re);
        }
        return re;
    }

    /** A new object with the same compiled pattern. Each copy keeps its own Matchers. */
    public FjsRegex copy() {
        FjsRegex c = new FjsRegex();
        c.source = source;
        c.flags = flags;
        c.isGlobal = isGlobal;
        c.ignoreCase = ignoreCase;
        c.multiline = multiline;
        c.dotAll = dotAll;
        c.groupCount = groupCount;
        c.javaPattern = javaPattern;
        c.compiled = compiled;
        c.firstFinder = firstFinder;
        c.root = root;
        c.anchoredStart = anchoredStart;
        c.rootNullable = rootNullable;
        c.ambiguous = ambiguous;
        c.boundedChoices = boundedChoices;
        c.width = width;
        c.maxSpan = maxSpan;
        return c;
    }

    private void parseFlags(String f) {
        for (Integer i = 0; i < f.length(); i++) {
            String c = f.substring(i, i + 1);
            Boolean dup = false;
            if (c == 'g') {
                dup = isGlobal;
                isGlobal = true;
            } else if (c == 'i') {
                dup = ignoreCase;
                ignoreCase = true;
            } else if (c == 'm') {
                dup = multiline;
                multiline = true;
            } else if (c == 's') {
                dup = dotAll;
                dotAll = true;
            } else if (c == 'u' || c == 'y' || c == 'd' || c == 'v') {
                throw syntaxError('The flag "' + c + '" is not supported');
            } else {
                throw syntaxError('Invalid flag "' + c + '"');
            }
            if (dup) {
                throw syntaxError('The flag "' + c + '" appears twice');
            }
        }
        // Keep the canonical order, as RegExp.prototype.flags does
        String out = '';
        for (String c : new List<String>{ 'g', 'i', 'm', 's' }) {
            if (f.contains(c)) {
                out += c;
            }
        }
        flags = out;
    }

    private static RegexException syntaxError(String message) {
        RegexException e = new RegexException('Invalid regular expression: ' + message);
        e.kind = 'SyntaxError';
        return e;
    }

    private static RegexException rangeError(String message) {
        RegexException e = new RegexException(message);
        e.kind = 'RangeError';
        return e;
    }

    private void build() {
        if (source.length() > MAX_PATTERN_LENGTH) {
            throw syntaxError('The pattern is too long (the limit is ' + MAX_PATTERN_LENGTH + ' characters)');
        }
        src = source;
        pos = 0;
        root = parseDisjunction(0);
        if (pos < src.length()) {
            throw syntaxError('Unmatched ")"');
        }
        analyze(root);
        annotate(root, new List<Integer>());
        checkShape(root, false);
        rootNullable = root.nullable;
        anchoredStart = !multiline && startsWithBol(root);
        width = Math.max(1, countWidth(root));
        Integer longest = maxLength(root);
        // Java matches a surrogate pair as one character, so one item can read two
        maxSpan = longest < 0 ? -1 : 2 * longest + 1;
        if (attemptBound(16) > READ_LIMIT) {
            throw syntaxError('The pattern can take too long to match (it can match the same text in too many ways)');
        }
        javaPattern = (ignoreCase ? '(?iu)' : '') + toJava(root);
        try {
            compiled = Pattern.compile(javaPattern);
            if (!rootNullable) {
                firstFinder = Pattern.compile((ignoreCase ? '(?iu)' : '') + finderSetToJava(root.first));
            }
        } catch (Exception e) {
            throw syntaxError(e.getMessage());
        }
    }

    // ---- Parsing (JavaScript syntax without the u flag) ----

    private Integer peek() {
        return pos < src.length() ? src.charAt(pos) : -1;
    }

    private Integer peekAt(Integer k) {
        return pos + k < src.length() ? src.charAt(pos + k) : -1;
    }

    private Node parseDisjunction(Integer depth) {
        if (depth > 50) {
            throw syntaxError('The pattern is nested too deeply');
        }
        List<Node> alts = new List<Node>{ parseAlternative(depth) };
        while (peek() == 124) {
            pos++;
            alts.add(parseAlternative(depth));
        }
        if (alts.size() == 1) {
            return alts[0];
        }
        Node n = newNode(N_ALT);
        n.items = alts;
        return n;
    }

    private Node parseAlternative(Integer depth) {
        Node seq = newNode(N_SEQ);
        while (pos < src.length() && peek() != 124 && peek() != 41) {
            seq.items.add(parseTerm(depth));
        }
        return seq;
    }

    private Node parseTerm(Integer depth) {
        Integer c = peek();
        if (c == 94) {
            pos++;
            return noQuantifier(newNode(N_BOL));
        }
        if (c == 36) {
            pos++;
            return noQuantifier(newNode(N_EOL));
        }
        if (c == 92 && (peekAt(1) == 98 || peekAt(1) == 66)) {
            Integer k = peekAt(1);
            pos += 2;
            return noQuantifier(newNode(k == 98 ? N_WORDB : N_NWORDB));
        }
        Node atom;
        if (c == 40) {
            pos++;
            Node g = newNode(N_GROUP);
            if (peek() == 63) {
                Integer k = peekAt(1);
                if (k == 58) {
                    pos += 2;
                } else if (k == 61 || k == 33) {
                    throw syntaxError('Lookahead ((?= and (?!) is not supported');
                } else if (k == 60 && (peekAt(2) == 61 || peekAt(2) == 33)) {
                    throw syntaxError('Lookbehind ((?<= and (?<!) is not supported');
                } else if (k == 60) {
                    throw syntaxError('Named groups ((?<name>...)) are not supported');
                } else {
                    throw syntaxError('Invalid group');
                }
            } else {
                g.capture = ++groupCount;
            }
            g.items.add(parseDisjunction(depth + 1));
            if (peek() != 41) {
                throw syntaxError('Unterminated group');
            }
            pos++;
            atom = g;
        } else if (c == 46) {
            pos++;
            atom = setNode(dotAll ? ALL : complementOf(LINE_TERMINATORS));
        } else if (c == 91) {
            atom = parseClass();
        } else if (c == 92) {
            atom = setNode(parseAtomEscape());
        } else if (c == 42 || c == 43 || c == 63) {
            throw syntaxError('Nothing to repeat');
        } else if (c == 123 && quantifierAhead()) {
            throw syntaxError('Nothing to repeat');
        } else {
            pos++;
            atom = setNode(new List<Integer>{ c, c });
        }
        return parseQuantifier(atom);
    }

    private Node noQuantifier(Node n) {
        Integer c = peek();
        if (c == 42 || c == 43 || c == 63 || (c == 123 && quantifierAhead())) {
            throw syntaxError('Nothing to repeat');
        }
        return n;
    }

    private Node setNode(List<Integer> chars) {
        Node n = newNode(N_SET);
        n.chars = chars;
        return n;
    }

    /** Whether { at pos starts a quantifier ({n}, {n,} or {n,m}); otherwise it is an ordinary character. */
    private Boolean quantifierAhead() {
        Integer i = pos + 1;
        Integer digits = 0;
        while (i < src.length() && src.charAt(i) >= 48 && src.charAt(i) <= 57) {
            i++;
            digits++;
        }
        if (digits == 0) {
            return false;
        }
        if (i < src.length() && src.charAt(i) == 125) {
            return true;
        }
        if (i >= src.length() || src.charAt(i) != 44) {
            return false;
        }
        i++;
        while (i < src.length() && src.charAt(i) >= 48 && src.charAt(i) <= 57) {
            i++;
        }
        return i < src.length() && src.charAt(i) == 125;
    }

    private Integer readNumber() {
        Integer startPos = pos;
        while (pos < src.length() && src.charAt(pos) >= 48 && src.charAt(pos) <= 57) {
            pos++;
        }
        String digits = src.substring(startPos, pos);
        // Very large counts are refused later; avoid an Integer overflow here
        return digits.length() > 6 ? 1000000 : Integer.valueOf(digits);
    }

    private Node parseQuantifier(Node atom) {
        Integer c = peek();
        Integer qmin;
        Integer qmax;
        if (c == 42) {
            qmin = 0;
            qmax = -1;
            pos++;
        } else if (c == 43) {
            qmin = 1;
            qmax = -1;
            pos++;
        } else if (c == 63) {
            qmin = 0;
            qmax = 1;
            pos++;
        } else if (c == 123 && quantifierAhead()) {
            pos++;
            qmin = readNumber();
            qmax = qmin;
            if (peek() == 44) {
                pos++;
                qmax = peek() == 125 ? -1 : readNumber();
            }
            pos++;
            if (qmax >= 0 && qmax < qmin) {
                throw syntaxError('The numbers are out of order in the quantifier');
            }
            if (qmin > MAX_REPEAT || qmax > MAX_REPEAT) {
                throw syntaxError('The repeat count is too large (the limit is ' + MAX_REPEAT + ')');
            }
        } else {
            return atom;
        }
        Node r = newNode(N_REPEAT);
        r.items.add(atom);
        r.min = qmin;
        r.max = qmax;
        if (peek() == 63) {
            pos++;
            r.lazy = true;
        }
        return r;
    }

    private List<Integer> parseAtomEscape() {
        pos++;
        if (pos >= src.length()) {
            throw syntaxError('\\ at the end of the pattern');
        }
        Integer c = src.charAt(pos);
        if (c >= 49 && c <= 57) {
            throw syntaxError('Backreferences (\\1 and the like) are not supported');
        }
        if (c == 107 || c == 112 || c == 80) {
            throw syntaxError(c == 107 ? 'Named backreferences (\\k) are not supported' : 'Unicode property escapes (\\p) are not supported');
        }
        return parseCommonEscape(false);
    }

    /** An escape after \ (pos at the character after \). Returns a set of characters. */
    private List<Integer> parseCommonEscape(Boolean inClass) {
        Integer c = src.charAt(pos);
        pos++;
        if (c == 100) {
            return DIGIT;
        }
        if (c == 68) {
            return complementOf(DIGIT);
        }
        if (c == 119) {
            return WORD;
        }
        if (c == 87) {
            return complementOf(WORD);
        }
        if (c == 115) {
            return SPACE;
        }
        if (c == 83) {
            return complementOf(SPACE);
        }
        Integer v;
        if (c == 110) {
            v = 10;
        } else if (c == 114) {
            v = 13;
        } else if (c == 116) {
            v = 9;
        } else if (c == 118) {
            v = 11;
        } else if (c == 102) {
            v = 12;
        } else if (c == 98 && inClass) {
            v = 8;
        } else if (c == 48) {
            if (peek() >= 48 && peek() <= 57) {
                throw syntaxError('Octal escapes are not supported');
            }
            v = 0;
        } else if (c >= 49 && c <= 57) {
            throw syntaxError('Octal escapes are not supported');
        } else if (c == 120 && hexAhead(2)) {
            v = hexValue(2);
        } else if (c == 117 && hexAhead(4)) {
            v = hexValue(4);
        } else if (c == 99) {
            Integer k = peek();
            if ((k >= 65 && k <= 90) || (k >= 97 && k <= 122)) {
                pos++;
                v = Math.mod(k, 32);
            } else {
                throw syntaxError('\\c must be followed by a letter');
            }
        } else if (c == 112 || c == 80) {
            throw syntaxError('Unicode property escapes (\\p) are not supported');
        } else {
            // An identity escape: the character itself
            v = c;
        }
        return new List<Integer>{ v, v };
    }

    private Boolean hexAhead(Integer count) {
        for (Integer i = 0; i < count; i++) {
            Integer k = peekAt(i);
            if (!((k >= 48 && k <= 57) || (k >= 65 && k <= 70) || (k >= 97 && k <= 102))) {
                return false;
            }
        }
        return true;
    }

    private Integer hexValue(Integer count) {
        Integer v = 0;
        for (Integer i = 0; i < count; i++) {
            Integer k = src.charAt(pos++);
            v = v * 16 + (k <= 57 ? k - 48 : (k <= 70 ? k - 55 : k - 87));
        }
        return v;
    }

    private Node parseClass() {
        pos++;
        Boolean negate = false;
        if (peek() == 94) {
            negate = true;
            pos++;
        }
        List<Integer> r = new List<Integer>();
        while (true) {
            if (pos >= src.length()) {
                throw syntaxError('Unterminated character class');
            }
            if (peek() == 93) {
                pos++;
                break;
            }
            List<Integer> a = classAtom();
            if (peek() == 45 && peekAt(1) != 93 && peekAt(1) != -1) {
                pos++;
                List<Integer> b = classAtom();
                Boolean singleA = a.size() == 2 && a[0] == a[1];
                Boolean singleB = b.size() == 2 && b[0] == b[1];
                if (singleA && singleB) {
                    if (a[0] > b[0]) {
                        throw syntaxError('Range out of order in character class');
                    }
                    r.add(a[0]);
                    r.add(b[0]);
                } else {
                    // A class escape at either end makes - an ordinary character
                    r.addAll(a);
                    r.addAll(new List<Integer>{ 45, 45 });
                    r.addAll(b);
                }
            } else {
                r.addAll(a);
            }
        }
        List<Integer> chars = normalize(r);
        return setNode(negate ? complementOf(chars) : chars);
    }

    private List<Integer> classAtom() {
        Integer c = peek();
        if (c == 92) {
            pos++;
            if (pos >= src.length()) {
                throw syntaxError('\\ at the end of the pattern');
            }
            Integer k = src.charAt(pos);
            if (k == 45) {
                pos++;
                return new List<Integer>{ 45, 45 };
            }
            return parseCommonEscape(true);
        }
        pos++;
        return new List<Integer>{ c, c };
    }

    // ---- Analysis ----

    /** nullable, first and deterministic of every node, bottom up. */
    private void analyze(Node n) {
        if (n.kind == N_SET) {
            n.nullable = false;
            n.first = n.chars;
            n.deterministic = true;
            return;
        }
        if (n.kind == N_BOL || n.kind == N_EOL || n.kind == N_WORDB || n.kind == N_NWORDB) {
            n.nullable = true;
            n.first = new List<Integer>();
            n.deterministic = true;
            return;
        }
        for (Node c : n.items) {
            analyze(c);
        }
        if (n.kind == N_GROUP) {
            Node c = n.items[0];
            n.nullable = c.nullable;
            n.first = c.first;
            n.deterministic = c.deterministic;
        } else if (n.kind == N_SEQ) {
            n.nullable = true;
            n.first = new List<Integer>();
            n.deterministic = true;
            for (Node c : n.items) {
                if (n.nullable) {
                    n.first = unionOf(n.first, c.first);
                }
                n.nullable = n.nullable && c.nullable;
                n.deterministic = n.deterministic && c.deterministic;
            }
        } else if (n.kind == N_ALT) {
            n.nullable = false;
            n.first = new List<Integer>();
            n.deterministic = true;
            List<Integer> seen = new List<Integer>();
            for (Node c : n.items) {
                n.nullable = n.nullable || c.nullable;
                List<Integer> f = closure(c.first);
                // Only one branch can start at a given character
                if (c.nullable || overlaps(seen, f) || !c.deterministic) {
                    n.deterministic = false;
                }
                seen = unionOf(seen, f);
                n.first = unionOf(n.first, c.first);
            }
        } else if (n.kind == N_REPEAT) {
            Node c = n.items[0];
            n.nullable = n.min == 0 || c.nullable;
            n.first = c.first;
            // Decided by annotate (whether it can be possessive)
            n.deterministic = false;
        }
    }

    private List<Integer> closure(List<Integer> s) {
        return ignoreCase ? caseClosure(s) : s;
    }

    /**
     * Passes down the characters that can come right after each node (follow), makes greedy quantifiers
     * possessive where that does not change the result, and decides which parts are deterministic (can match
     * in only one way from a given position).
     */
    private void annotate(Node n, List<Integer> follow) {
        if (n.kind == N_GROUP) {
            annotate(n.items[0], follow);
            n.deterministic = n.items[0].deterministic;
        } else if (n.kind == N_ALT) {
            n.deterministic = true;
            List<Integer> seen = new List<Integer>();
            for (Node c : n.items) {
                annotate(c, follow);
                List<Integer> f = closure(c.first);
                // Only one branch may be able to start at a given character
                if (!c.deterministic || c.nullable || overlaps(seen, f)) {
                    n.deterministic = false;
                }
                seen = unionOf(seen, f);
            }
        } else if (n.kind == N_SEQ) {
            n.deterministic = true;
            List<Integer> f = follow;
            for (Integer i = n.items.size() - 1; i >= 0; i--) {
                Node c = n.items[i];
                annotate(c, f);
                n.deterministic = n.deterministic && c.deterministic;
                f = c.nullable ? unionOf(c.first, f) : c.first;
            }
        } else if (n.kind == N_REPEAT) {
            Node c = n.items[0];
            // After a round of the child can come another round (the loop) or what follows the repeat
            annotate(c, n.max == 1 ? follow : unionOf(c.first, follow));
            Boolean disjoint = !overlaps(closure(c.first), closure(follow));
            if (n.min == n.max) {
                n.deterministic = c.deterministic;
            } else if (c.deterministic && !c.nullable && disjoint) {
                // Giving back a round cannot help: what follows cannot start with a character the child consumed
                n.possessive = !n.lazy;
                n.deterministic = true;
            } else {
                n.deterministic = false;
            }
        }
    }

    /**
     * Refuses the forms whose worst case cannot be bounded, and counts the cost factors:
     * - a part repeated more than once must be deterministic and must not match the empty string
     * - a capturing group inside a repeated part is refused (JavaScript and Java keep different values for it)
     * - each repeat that is not deterministic multiplies the number of paths: by its count range if bounded, by the
     *   input length if not (at most MAX_AMBIGUOUS of these); a non-deterministic alternation by its branches
     */
    private void checkShape(Node n, Boolean insideRepeat) {
        if (n.kind == N_GROUP) {
            if (insideRepeat && n.capture > 0) {
                throw syntaxError('A capturing group inside a repeated part is not supported (use (?:...))');
            }
            checkShape(n.items[0], insideRepeat);
            return;
        }
        if (n.kind == N_SEQ || n.kind == N_ALT) {
            for (Node c : n.items) {
                checkShape(c, insideRepeat);
            }
            if (n.kind == N_ALT && !n.deterministic) {
                boundedChoices = Math.min(boundedChoices * n.items.size(), 1000000000L);
            }
            return;
        }
        if (n.kind == N_REPEAT) {
            Node c = n.items[0];
            Boolean repeated = n.max != 1;
            if (repeated && (!c.deterministic || c.nullable)) {
                throw syntaxError('A repeated part must match in only one way (for example (a+)+ or (a|ab)* is not supported)');
            }
            if (c.kind == N_GROUP && c.capture > 0) {
                // A capturing group repeated directly keeps its last round in both languages
                if (insideRepeat) {
                    throw syntaxError('A capturing group inside a repeated part is not supported (use (?:...))');
                }
                checkShape(c.items[0], insideRepeat || repeated);
            } else {
                checkShape(c, insideRepeat || repeated);
            }
            if (!n.deterministic && n.min != n.max) {
                if (n.max == -1) {
                    ambiguous++;
                    if (ambiguous > MAX_AMBIGUOUS) {
                        throw syntaxError('The pattern can take too long to match (too many repeats that overlap with what follows them)');
                    }
                } else {
                    boundedChoices = Math.min(boundedChoices * (n.max - n.min + 1), 1000000000L);
                }
            }
        }
    }

    private static Boolean startsWithBol(Node n) {
        if (n.kind == N_BOL) {
            return true;
        }
        if (n.kind == N_SEQ) {
            return !n.items.isEmpty() && startsWithBol(n.items[0]);
        }
        if (n.kind == N_GROUP) {
            return startsWithBol(n.items[0]);
        }
        if (n.kind == N_ALT) {
            for (Node c : n.items) {
                if (!startsWithBol(c)) {
                    return false;
                }
            }
            return true;
        }
        return false;
    }

    /**
     * The most reads at one input position along one path. Items of a sequence are tried at the same position only
     * while the earlier ones can end there: an item that can match the empty string, or a repeat with a variable
     * count (its child is tried once more and fails before what follows is tried). Within such a window every
     * character set reads once; the branches of an alternation are tried at the same position; ^ and $ read
     * nothing, and the lookarounds of the multiline anchors and of \b read one or two characters each.
     */
    private Integer countWidth(Node n) {
        if (n.kind == N_SET) {
            return 1;
        }
        if (n.kind == N_BOL || n.kind == N_EOL) {
            return multiline ? 1 : 0;
        }
        if (n.kind == N_WORDB || n.kind == N_NWORDB) {
            return 4;
        }
        if (n.kind == N_GROUP || n.kind == N_REPEAT) {
            return countWidth(n.items[0]);
        }
        if (n.kind == N_ALT) {
            Integer w = 0;
            for (Node c : n.items) {
                w += countWidth(c);
            }
            return w;
        }
        // N_SEQ: the largest window of items tried at one position
        Integer best = 0;
        for (Integer i = 0; i < n.items.size(); i++) {
            Integer w = 0;
            for (Integer k = i; k < n.items.size(); k++) {
                Node c = n.items[k];
                w += countWidth(c);
                Boolean passesOn = c.nullable || (c.kind == N_REPEAT && c.min != c.max);
                if (!passesOn) {
                    break;
                }
            }
            best = Math.max(best, w);
        }
        return best;
    }

    /**
     * The most characters the pattern can match, or -1 if there is no limit. An attempt reads only at the positions
     * from its start to that many characters after it; the lookarounds read next to them and are counted in width.
     */
    private static Integer maxLength(Node n) {
        if (n.kind == N_SET) {
            return 1;
        }
        if (n.kind == N_GROUP) {
            return maxLength(n.items[0]);
        }
        if (n.kind == N_REPEAT) {
            Integer c = maxLength(n.items[0]);
            if (n.max == -1 || c < 0) {
                return -1;
            }
            Long r = c;
            r = r * n.max;
            return r > READ_LIMIT ? -1 : r.intValue();
        }
        if (n.kind == N_ALT || n.kind == N_SEQ) {
            Long r = 0;
            for (Node c : n.items) {
                Integer l = maxLength(c);
                if (l < 0) {
                    return -1;
                }
                Long ll = l;
                r = n.kind == N_ALT ? Math.max(r, ll) : r + ll;
            }
            return r > READ_LIMIT ? -1 : r.intValue();
        }
        return 0;
    }

    // ---- Cost bounds ----

    /** The most reads of one match attempt on a remaining input of length m. */
    @TestVisible
    private Long attemptBound(Integer m) {
        if (boundedChoices > READ_LIMIT) {
            return READ_LIMIT + 1;
        }
        Long paths = boundedChoices;
        for (Integer i = 0; i < ambiguous; i++) {
            paths = paths * (m + 1);
            if (paths > READ_LIMIT) {
                return READ_LIMIT + 1;
            }
        }
        Long positions = maxSpan >= 0 ? Math.min(m + 1, maxSpan) : m + 1;
        Long r = paths * positions;
        if (r > READ_LIMIT) {
            return READ_LIMIT + 1;
        }
        return r * width;
    }

    /** The most reads of a search that tries every start position from fromIndex to the end. */
    @TestVisible
    private Long searchBound(Integer len, Integer fromIndex) {
        Integer m = len - fromIndex;
        Long one = attemptBound(m);
        if (anchoredStart) {
            return one;
        }
        if (one > READ_LIMIT) {
            return one;
        }
        return one * (m + 1);
    }

    // ---- Translation into Java syntax ----

    private static final String W_CLASS = '[A-Za-z0-9_]';

    private String toJava(Node n) {
        if (n.kind == N_SET) {
            return setToJava(n.chars);
        }
        if (n.kind == N_BOL) {
            return multiline ? '(?:^|(?<=[\\n\\r\\u2028\\u2029]))' : '^';
        }
        if (n.kind == N_EOL) {
            return multiline ? '(?=[\\n\\r\\u2028\\u2029]|\\z)' : '\\z';
        }
        if (n.kind == N_WORDB) {
            return '(?-i:(?:(?<=' + W_CLASS + ')(?!' + W_CLASS + ')|(?<!' + W_CLASS + ')(?=' + W_CLASS + ')))';
        }
        if (n.kind == N_NWORDB) {
            return '(?-i:(?:(?<=' + W_CLASS + ')(?=' + W_CLASS + ')|(?<!' + W_CLASS + ')(?!' + W_CLASS + ')))';
        }
        if (n.kind == N_GROUP) {
            return (n.capture > 0 ? '(' : '(?:') + toJava(n.items[0]) + ')';
        }
        if (n.kind == N_ALT) {
            List<String> parts = new List<String>();
            for (Node c : n.items) {
                parts.add(toJava(c));
            }
            return '(?:' + String.join(parts, '|') + ')';
        }
        if (n.kind == N_SEQ) {
            String out = '';
            for (Integer i = 0; i < n.items.size(); i++) {
                Node c = n.items[i];
                Node next = i + 1 < n.items.size() ? n.items[i + 1] : null;
                if (next != null && (isSingle(singleBase(c), 55296, 56319) && isSingle(singleBase(next), 56320, 57343))
                    && (c.kind == N_REPEAT || next.kind == N_REPEAT)) {
                    throw syntaxError('A quantifier on half of a surrogate pair (such as an emoji) is not supported (use (?:...) around the pair)');
                }
                if (isSingle(c, 55296, 56319) && next != null && isSingle(next, 56320, 57343)) {
                    // Java matches a surrogate pair as one code point, so a high and a low surrogate in a row are
                    // given as that code point (case folding does not apply to surrogates in JavaScript)
                    Integer cp = 65536 + (c.chars[0] - 55296) * 1024 + (next.chars[0] - 56320);
                    out += '(?-i:\\x{' + toHex(cp) + '})';
                    i++;
                } else {
                    out += toJava(c);
                }
            }
            return out;
        }
        // N_REPEAT
        Node c = n.items[0];
        String atom = toJava(c);
        if (!(c.kind == N_GROUP || (c.kind == N_SET && !atom.startsWith('(')))) {
            atom = '(?:' + atom + ')';
        }
        String q;
        if (n.min == 0 && n.max == -1) {
            q = '*';
        } else if (n.min == 1 && n.max == -1) {
            q = '+';
        } else if (n.min == 0 && n.max == 1) {
            q = '?';
        } else if (n.max == -1) {
            q = '{' + n.min + ',}';
        } else if (n.min == n.max) {
            q = '{' + n.min + '}';
        } else {
            q = '{' + n.min + ',' + n.max + '}';
        }
        return atom + q + (n.lazy ? '?' : '') + (n.possessive ? '+' : '');
    }

    private static String toHex(Integer c) {
        String digits = '0123456789ABCDEF';
        String out = '';
        Integer v = c;
        do {
            Integer d = Math.mod(v, 16);
            out = digits.substring(d, d + 1) + out;
            v = v / 16;
        } while (v > 0);
        return out;
    }

    private static String charToJava(Integer c) {
        if ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122)) {
            return String.fromCharArray(new List<Integer>{ c });
        }
        return '\\x{' + toHex(c) + '}';
    }

    /** The repeated part of a repeat, or the node itself. */
    private static Node singleBase(Node n) {
        return n.kind == N_REPEAT ? n.items[0] : n;
    }

    /** Whether the node is a set of one character in the range lo to hi. */
    private static Boolean isSingle(Node n, Integer lo, Integer hi) {
        return n.kind == N_SET && n.chars.size() == 2 && n.chars[0] == n.chars[1] && n.chars[0] >= lo && n.chars[0] <= hi;
    }

    /** The first set for the candidate search. A high surrogate can start a pair, which Java reads as one code point. */
    private static String finderSetToJava(List<Integer> chars) {
        for (Integer i = 0; i < chars.size(); i += 2) {
            if (chars[i] <= 56319 && chars[i + 1] >= 55296) {
                return '(?:' + setToJava(chars) + '|[\\x{10000}-\\x{10FFFF}])';
            }
        }
        return setToJava(chars);
    }

    private static String setToJava(List<Integer> chars) {
        if (chars.isEmpty()) {
            // Matches nothing
            return '(?!)';
        }
        if (chars.size() == 2 && chars[0] == chars[1]) {
            return charToJava(chars[0]);
        }
        String out = '[';
        Boolean highs = false;
        Boolean lows = false;
        for (Integer i = 0; i < chars.size(); i += 2) {
            out += charToJava(chars[i]);
            if (chars[i + 1] != chars[i]) {
                out += '-' + charToJava(chars[i + 1]);
            }
            if (chars[i] <= 55296 && chars[i + 1] >= 56319) {
                highs = true;
            }
            if (chars[i] <= 56320 && chars[i + 1] >= 57343) {
                lows = true;
            }
        }
        // Java matches a surrogate pair as one code point; a set with every surrogate also takes those
        if (highs && lows) {
            out += '\\x{10000}-\\x{10FFFF}';
        }
        return out + ']';
    }

    // ---- Matching ----

    // The number of Matchers created (for tests)
    @TestVisible
    private static Integer matchersCreated = 0;

    private Matcher matcherFor(String s, Long cost) {
        if (matcher == null || !s.equals(matcherInput) || spent + cost > READ_LIMIT) {
            matchersCreated++;
            matcher = compiled.matcher(s);
            matcher.useAnchoringBounds(false);
            matcher.useTransparentBounds(true);
            matcherInput = s;
            spent = 0;
        }
        spent += cost;
        return matcher;
    }

    private static void step(Integer n) {
        if (meter != null) {
            meter.step(n);
        }
    }

    /** The first match that starts at fromIndex or later, or null. */
    public Match exec(String s, Integer fromIndex) {
        Integer len = s.length();
        if (fromIndex > len) {
            return null;
        }
        step(1);
        try {
            Long whole = searchBound(len, fromIndex);
            if (whole <= READ_LIMIT) {
                Matcher m = matcherFor(s, whole);
                m.region(fromIndex, len);
                return m.find() ? toMatch(m) : null;
            }
            // Too much for one Matcher: try each start position, with a new Matcher whenever needed
            Long total = 0;
            for (Integer i = fromIndex; i <= len; i++) {
                if (anchoredStart && i > 0) {
                    return null;
                }
                if (!rootNullable) {
                    i = nextCandidate(s, i);
                    if (i < 0) {
                        return null;
                    }
                }
                Long one = attemptBound(len - i);
                if (one > READ_LIMIT) {
                    throw rangeError('The string is too long to match safely with this pattern (' + len + ' characters)');
                }
                total += one;
                if (total > SEARCH_LIMIT) {
                    throw rangeError('The string is too long to search safely with this pattern (' + len + ' characters; starting the pattern with ^ makes the search much cheaper)');
                }
                step(1);
                Matcher m = matcherFor(s, one);
                m.region(i, len);
                if (m.lookingAt()) {
                    return toMatch(m);
                }
            }
            return null;
        } catch (StringException e) {
            throw rangeError('The pattern needs too much memory for this string (' + e.getMessage() + ')');
        }
    }

    /** The next position from i where a match can start, or -1. Reads in chunks so that no Matcher reads too much. */
    private Integer nextCandidate(String s, Integer i) {
        Integer len = s.length();
        while (i < len) {
            Integer chunkEnd = Math.min(len, i + FINDER_CHUNK);
            Long cost = chunkEnd - i + 2;
            if (finder == null || !s.equals(finderInput) || finderSpent + cost > READ_LIMIT) {
                finder = firstFinder.matcher(s);
                finderInput = s;
                finderSpent = 0;
            }
            finderSpent += cost;
            finder.region(i, chunkEnd);
            step(1);
            if (finder.find()) {
                return finder.start();
            }
            i = chunkEnd;
        }
        return -1;
    }

    private Match toMatch(Matcher m) {
        Match r = new Match();
        r.startIndex = m.start();
        r.endIndex = m.end();
        for (Integer g = 0; g <= groupCount; g++) {
            r.groups.add(m.group(g));
        }
        return r;
    }

    public Boolean test(String s) {
        return exec(s, 0) != null;
    }

    /** All matches from the start, as with the g flag (an empty match moves on by one). */
    public List<Match> matchAll(String s) {
        List<Match> out = new List<Match>();
        Integer i = 0;
        while (i <= s.length()) {
            Match m = exec(s, i);
            if (m == null) {
                break;
            }
            out.add(m);
            i = m.endIndex == m.startIndex ? m.endIndex + 1 : m.endIndex;
        }
        return out;
    }

    /** String.prototype.replace and replaceAll with this pattern and a replacement string ($&, $1, $$ and so on). */
    public String replace(String s, String replacement, Boolean all) {
        List<Match> matches = all ? matchAll(s) : new List<Match>();
        if (!all) {
            Match m = exec(s, 0);
            if (m != null) {
                matches.add(m);
            }
        }
        if (matches.isEmpty()) {
            return s;
        }
        List<String> parts = new List<String>();
        Integer last = 0;
        Integer work = 0;
        for (Match m : matches) {
            parts.add(s.substring(last, m.startIndex));
            parts.add(expand(replacement, s, m));
            last = m.endIndex;
            if (++work == 1024) {
                step(work);
                work = 0;
            }
        }
        step(work);
        parts.add(s.substring(last));
        return String.join(parts, '');
    }

    public String expand(String replacement, String s, Match m) {
        return expand(replacement, s, m, groupCount);
    }

    /** Expands $$, $&, $`, $' and $n in a replacement string, as in JavaScript. */
    public static String expand(String replacement, String s, Match m, Integer groupCount) {
        if (!replacement.contains('$')) {
            return replacement;
        }
        String out = '';
        Integer len = replacement.length();
        Integer i = 0;
        while (i < len) {
            Integer c = replacement.charAt(i);
            if (c != 36 || i + 1 >= len) {
                out += replacement.substring(i, i + 1);
                i++;
                continue;
            }
            Integer k = replacement.charAt(i + 1);
            if (k == 36) {
                out += '$';
                i += 2;
            } else if (k == 38) {
                out += m.groups[0];
                i += 2;
            } else if (k == 96) {
                out += s.substring(0, m.startIndex);
                i += 2;
            } else if (k == 39) {
                out += s.substring(m.endIndex);
                i += 2;
            } else if (k >= 48 && k <= 57) {
                Integer one = k - 48;
                Integer two = i + 2 < len && replacement.charAt(i + 2) >= 48 && replacement.charAt(i + 2) <= 57
                    ? one * 10 + (replacement.charAt(i + 2) - 48) : -1;
                if (two >= 1 && two <= groupCount) {
                    String g = m.groups[two];
                    out += g == null ? '' : g;
                    i += 3;
                } else if (one >= 1 && one <= groupCount) {
                    String g = m.groups[one];
                    out += g == null ? '' : g;
                    i += 2;
                } else {
                    out += '$';
                    i++;
                }
            } else {
                out += '$';
                i++;
            }
        }
        return out;
    }

    /**
     * String.prototype.split with this pattern, as in JavaScript: captured groups are put between the pieces, an
     * empty match at the position of the previous split is skipped, and lim limits the number of pieces (null: none).
     * Unmatched groups are null.
     */
    public List<String> split(String s, Integer lim) {
        List<String> out = new List<String>();
        if (lim != null && lim == 0) {
            return out;
        }
        Integer len = s.length();
        if (len == 0) {
            Match m0 = exec(s, 0);
            if (m0 == null) {
                out.add(s);
            }
            return out;
        }
        Integer p = 0;
        Integer q = 0;
        while (q < len) {
            Match m = exec(s, q);
            if (m == null || m.startIndex >= len) {
                break;
            }
            Integer e = Math.min(m.endIndex, len);
            if (e == p) {
                q = m.startIndex + 1;
                continue;
            }
            out.add(s.substring(p, m.startIndex));
            if (lim != null && out.size() == lim) {
                return out;
            }
            for (Integer g = 1; g <= groupCount; g++) {
                out.add(m.groups[g]);
                if (lim != null && out.size() == lim) {
                    return out;
                }
            }
            p = e;
            q = p;
        }
        out.add(s.substring(p));
        return out;
    }

    /** A string that matches s literally when used as a pattern (the syntax characters get a backslash). */
    private static final String SYNTAX_CHARS = '^$\\.*+?()[]{}|/';
    private static final String OTHER_PUNCTUATORS = ',-=<>#&!%:;@~\'`"';
    private static final Set<Integer> WHITE_SPACE = new Set<Integer>{
        9, 10, 11, 12, 13, 32, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202,
        8232, 8233, 8239, 8287, 12288, 65279
    };
    private static final Map<Integer, String> CONTROL_ESCAPES = new Map<Integer, String>{
        9 => '\\t', 10 => '\\n', 11 => '\\v', 12 => '\\f', 13 => '\\r'
    };

    /**
     * RegExp.escape, with the same result as JavaScript: a leading letter or digit and the other punctuators become
     * \xHH, the syntax characters get a backslash, and white space, line terminators and lone surrogates become
     * control escapes, \xHH or \uHHHH.
     */
    public static String escape(String s) {
        // charAt, not getChars: getChars converts backslash sequences in the string
        Integer n = s.length();
        List<Integer> units = new List<Integer>();
        for (Integer i = 0; i < n; i++) {
            units.add(s.charAt(i));
        }
        List<String> out = new List<String>();
        for (Integer i = 0; i < n; i++) {
            Integer c = units[i];
            String ch = String.fromCharArray(new List<Integer>{ c });
            Boolean surrogate = c >= 55296 && c <= 57343;
            Boolean paired = surrogate && (c <= 56319 ? i + 1 < n && units[i + 1] >= 56320 && units[i + 1] <= 57343
                : i > 0 && units[i - 1] >= 55296 && units[i - 1] <= 56319);
            if (i == 0 && ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122))) {
                out.add(hexEscape(c));
            } else if (c < 128 && SYNTAX_CHARS.contains(ch)) {
                out.add('\\' + ch);
            } else if (c < 128 && OTHER_PUNCTUATORS.contains(ch)) {
                out.add(hexEscape(c));
            } else if (CONTROL_ESCAPES.containsKey(c)) {
                out.add(CONTROL_ESCAPES.get(c));
            } else if (WHITE_SPACE.contains(c) || (surrogate && !paired)) {
                out.add(hexEscape(c));
            } else {
                out.add(ch);
            }
        }
        step(n);
        return String.join(out, '');
    }

    private static String hexEscape(Integer c) {
        String h = '';
        Integer v = c;
        Integer digits = c <= 255 ? 2 : 4;
        for (Integer k = 0; k < digits; k++) {
            h = '0123456789abcdef'.substring(Math.mod(v, 16), Math.mod(v, 16) + 1) + h;
            v = v / 16;
        }
        return (digits == 2 ? '\\x' : '\\u') + h;
    }

    public override String toString() {
        return '/' + source + '/' + flags;
    }
}
