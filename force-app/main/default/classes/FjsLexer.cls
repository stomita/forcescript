/**
 * The ForceScript lexer. Converts the source to UTF-16 code units (String.getChars), scans them by hand and
 * produces a list of tokens.
 * Matching ${ } inside template literals is tracked with a stack of braces.
 */
public with sharing class FjsLexer {
    public static final Integer EOF = 0;
    public static final Integer NAME = 1;
    public static final Integer NUM = 2;
    public static final Integer STR = 3;
    public static final Integer PUNCT = 4;
    public static final Integer TEMPLATE = 5;
    public static final Integer REGEX = 6;

    public static final Integer MAX_SOURCE_LENGTH = 200000;
    public static final Integer MAX_TOKENS = 50000;

    public class Token {
        public Integer kind;
        // NAME: the name, PUNCT: the symbol, STR: the value, TEMPLATE: the value (with escapes resolved), NUM: the source text
        public String text;
        public Object num;
        public String raw;
        public Boolean head = false;
        public Boolean tail = false;
        public Integer startPos;
        public Integer endPos;
        public Boolean nlBefore = false;
        // REGEX: the flags (text is the pattern)
        public String flags;
    }

    private static final Set<String> PUNCT4 = new Set<String>{ '>>>=' };
    private static final Set<String> PUNCT3 = new Set<String>{
        '...', '===', '!==', '**=', '<<=', '>>=', '>>>', '&&=', '||=', '??='
    };
    private static final Set<String> PUNCT2 = new Set<String>{
        '=>', '==', '!=', '<=', '>=', '&&', '||', '??', '?.', '++', '--',
        '+=', '-=', '*=', '/=', '%=', '**', '<<', '>>', '&=', '|=', '^='
    };
    private static final Set<String> PUNCT1 = new Set<String>{
        '{', '}', '(', ')', '[', ']', ';', ',', '<', '>', '+', '-', '*', '/', '%',
        '&', '|', '^', '!', '~', '?', ':', '=', '.', '@', '#'
    };

    private static final Integer C_TAB = 9;
    private static final Integer C_LF = 10;
    private static final Integer C_VT = 11;
    private static final Integer C_FF = 12;
    private static final Integer C_CR = 13;
    private static final Integer C_SPACE = 32;
    private static final Integer C_DQUOTE = 34;
    private static final Integer C_DOLLAR = 36;
    private static final Integer C_SQUOTE = 39;
    private static final Integer C_STAR = 42;
    private static final Integer C_DOT = 46;
    private static final Integer C_SLASH = 47;
    private static final Integer C_0 = 48;
    private static final Integer C_9 = 57;
    private static final Integer C_BACKSLASH = 92;
    private static final Integer C_LBRACKET = 91;
    private static final Integer C_RBRACKET = 93;
    private static final Integer C_UNDERSCORE = 95;
    private static final Integer C_BACKTICK = 96;
    private static final Integer C_LBRACE = 123;
    private static final Integer C_RBRACE = 125;
    private static final Integer C_LS = 8232;
    private static final Integer C_PS = 8233;

    private String src;
    private List<Integer> cs;
    private Integer n;
    private Integer pos = 0;
    private Boolean sawNewline = false;
    private List<Integer> lineStarts = new List<Integer>{ 0 };
    private List<Boolean> braceStack = new List<Boolean>(); // true: the ${ of a template, false: an ordinary {
    public List<Token> tokens = new List<Token>();

    public FjsLexer(String source) {
        if (source == null) {
            source = '';
        }
        if (source.length() > MAX_SOURCE_LENGTH) {
            throw FjsException.syntaxError('The source is too long (the limit is ' + MAX_SOURCE_LENGTH + ' characters)', 1, 1);
        }
        src = source;
        cs = toCodeUnits(source);
        n = cs.size();
        run();
    }

    /**
     * Converts a string to a list of UTF-16 code units.
     * String.getChars() is fast, but it converts backslash sequences in the string (such as a backslash followed by n)
     * into a single character, and fails with an internal error on sequences it cannot convert (such as a backslash,
     * u and an opening brace) (observed on API 68.0).
     * So when the string contains a backslash, it is read one character at a time with charAt.
     */
    public static List<Integer> toCodeUnits(String s) {
        if (s.indexOf('\\') < 0) {
            return s.getChars();
        }
        Integer len = s.length();
        List<Integer> out = new List<Integer>();
        for (Integer i = 0; i < len; i++) {
            out.add(s.charAt(i));
        }
        return out;
    }

    /** Converts a position (counted from 0) to a line and column (counted from 1). */
    public List<Integer> lineCol(Integer offset) {
        Integer lo = 0;
        Integer hi = lineStarts.size() - 1;
        while (lo < hi) {
            Integer mid = (lo + hi + 1) / 2;
            if (lineStarts[mid] <= offset) {
                lo = mid;
            } else {
                hi = mid - 1;
            }
        }
        return new List<Integer>{ lo + 1, offset - lineStarts[lo] + 1 };
    }

    private FjsException error(String message, Integer offset) {
        List<Integer> lc = lineCol(offset);
        return FjsException.syntaxError(message, lc[0], lc[1]);
    }

    private void run() {
        while (true) {
            skipSpaceAndComments();
            Token t = new Token();
            t.startPos = pos;
            t.nlBefore = sawNewline;
            sawNewline = false;
            if (pos >= n) {
                t.kind = EOF;
                t.text = '';
                t.endPos = pos;
                tokens.add(t);
                break;
            }
            Integer c = cs[pos];
            if (isIdStart(c)) {
                readName(t);
            } else if ((c >= C_0 && c <= C_9) || (c == C_DOT && pos + 1 < n && cs[pos + 1] >= C_0 && cs[pos + 1] <= C_9)) {
                readNumber(t);
            } else if (c == C_SQUOTE || c == C_DQUOTE) {
                readString(t, c);
            } else if (c == C_BACKTICK) {
                pos++;
                t.head = true;
                readTemplate(t);
            } else if (c == C_RBRACE && !braceStack.isEmpty() && braceStack[braceStack.size() - 1]) {
                braceStack.remove(braceStack.size() - 1);
                pos++;
                readTemplate(t);
            } else if (c == C_SLASH && regexAllowed()) {
                readRegex(t);
            } else {
                readPunct(t);
            }
            t.endPos = pos;
            tokens.add(t);
            FjsBudget.step(1);
            if (tokens.size() > MAX_TOKENS) {
                throw error('Too many tokens (the limit is ' + MAX_TOKENS + ')', t.startPos);
            }
        }
    }

    // Names after which / starts a regular expression rather than a division
    private static final Set<String> REGEX_AFTER_NAMES = new Set<String>{
        'return', 'typeof', 'case', 'do', 'else', 'in', 'of', 'instanceof', 'new', 'delete', 'throw', 'void', 'yield', 'await'
    };

    /** Whether / at this point starts a regular expression: where an expression can start, after the previous token. */
    private Boolean regexAllowed() {
        if (tokens.isEmpty()) {
            return true;
        }
        Token prev = tokens[tokens.size() - 1];
        if (prev.kind == PUNCT) {
            return !(prev.text.equals(')') || prev.text.equals(']') || prev.text.equals('++') || prev.text.equals('--'));
        }
        if (prev.kind == NAME) {
            return REGEX_AFTER_NAMES.contains(prev.text);
        }
        if (prev.kind == TEMPLATE) {
            // A template part that ends with ${ is followed by an expression
            return !prev.tail;
        }
        return false;
    }

    /** /pattern/flags. The pattern itself is checked by the parser (FjsRegex). */
    private void readRegex(Token t) {
        Integer startPos = pos;
        pos++;
        Boolean inClass = false;
        while (true) {
            if (pos >= n || isLineTerminator(cs[pos])) {
                throw error('Unterminated regular expression', startPos);
            }
            Integer c = cs[pos];
            if (c == C_BACKSLASH) {
                pos++;
                if (pos >= n || isLineTerminator(cs[pos])) {
                    throw error('Unterminated regular expression', startPos);
                }
            } else if (c == C_LBRACKET) {
                inClass = true;
            } else if (c == C_RBRACKET) {
                inClass = false;
            } else if (c == C_SLASH && !inClass) {
                break;
            }
            pos++;
        }
        t.kind = REGEX;
        t.text = src.substring(startPos + 1, pos);
        pos++;
        Integer flagStart = pos;
        while (pos < n && isIdPart(cs[pos])) {
            pos++;
        }
        t.flags = src.substring(flagStart, pos);
    }

    private void newline() {
        sawNewline = true;
        lineStarts.add(pos);
    }

    private Boolean isLineTerminator(Integer c) {
        return c == C_LF || c == C_CR || c == C_LS || c == C_PS;
    }

    /** Advances past one line break (CR LF counts as one). */
    private void consumeLineTerminator() {
        Integer c = cs[pos];
        pos++;
        if (c == C_CR && pos < n && cs[pos] == C_LF) {
            pos++;
        }
        newline();
    }

    private Boolean isSpace(Integer c) {
        return c == C_SPACE || c == C_TAB || c == C_VT || c == C_FF || c == 160 || c == 65279 ||
            c == 5760 || (c >= 8192 && c <= 8202) || c == 8239 || c == 8287 || c == 12288;
    }

    private void skipSpaceAndComments() {
        while (pos < n) {
            Integer c = cs[pos];
            if (isSpace(c)) {
                pos++;
            } else if (isLineTerminator(c)) {
                consumeLineTerminator();
            } else if (c == C_SLASH && pos + 1 < n && cs[pos + 1] == C_SLASH) {
                pos += 2;
                while (pos < n && !isLineTerminator(cs[pos])) {
                    pos++;
                }
            } else if (c == C_SLASH && pos + 1 < n && cs[pos + 1] == C_STAR) {
                Integer startPos = pos;
                pos += 2;
                Boolean closed = false;
                while (pos < n) {
                    Integer d = cs[pos];
                    if (d == C_STAR && pos + 1 < n && cs[pos + 1] == C_SLASH) {
                        pos += 2;
                        closed = true;
                        break;
                    }
                    if (isLineTerminator(d)) {
                        consumeLineTerminator();
                    } else {
                        pos++;
                    }
                }
                if (!closed) {
                    throw error('Unterminated comment', startPos);
                }
            } else {
                break;
            }
        }
    }

    private Boolean isIdStart(Integer c) {
        if ((c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == C_DOLLAR || c == C_UNDERSCORE) {
            return true;
        }
        if (c < 128) {
            return false;
        }
        return String.fromCharArray(new List<Integer>{ c }).isAlpha();
    }

    private Boolean isIdPart(Integer c) {
        if (isIdStart(c) || (c >= C_0 && c <= C_9)) {
            return true;
        }
        if (c < 128) {
            return false;
        }
        return c == 8204 || c == 8205 || String.fromCharArray(new List<Integer>{ c }).isAlphanumeric();
    }

    private void readName(Token t) {
        Integer startPos = pos;
        pos++;
        while (pos < n && isIdPart(cs[pos])) {
            pos++;
        }
        if (pos < n && cs[pos] == C_BACKSLASH) {
            throw error('Escapes in names are not supported', pos);
        }
        t.kind = NAME;
        t.text = src.substring(startPos, pos);
    }

    private Integer digitValue(Integer c) {
        if (c >= C_0 && c <= C_9) {
            return c - C_0;
        }
        if (c >= 97 && c <= 102) {
            return c - 87;
        }
        if (c >= 65 && c <= 70) {
            return c - 55;
        }
        return 99;
    }

    /** Reads a run of digits (including _ separators). Returns the number of digits read. */
    private Integer readDigits(Integer radix) {
        Integer count = 0;
        Boolean lastWasDigit = false;
        while (pos < n) {
            Integer c = cs[pos];
            if (c == C_UNDERSCORE) {
                Boolean nextIsDigit = pos + 1 < n && digitValue(cs[pos + 1]) < radix;
                if (!lastWasDigit || !nextIsDigit) {
                    throw error('Invalid position of the _ numeric separator', pos);
                }
                lastWasDigit = false;
                pos++;
                continue;
            }
            if (digitValue(c) >= radix) {
                break;
            }
            lastWasDigit = true;
            count++;
            pos++;
        }
        return count;
    }

    private void readNumber(Token t) {
        Integer startPos = pos;
        t.kind = NUM;
        Integer c = cs[pos];
        Integer radix = 10;
        if (c == C_0 && pos + 1 < n) {
            Integer d = cs[pos + 1];
            if (d == 120 || d == 88) {
                radix = 16;
            } else if (d == 111 || d == 79) {
                radix = 8;
            } else if (d == 98 || d == 66) {
                radix = 2;
            }
        }
        if (radix != 10) {
            pos += 2;
            Integer digitsStart = pos;
            if (readDigits(radix) == 0) {
                throw error('Invalid number', startPos);
            }
            Decimal v = 0;
            for (Integer i = digitsStart; i < pos; i++) {
                if (cs[i] != C_UNDERSCORE) {
                    v = v * radix + digitValue(cs[i]);
                }
            }
            t.num = normalizeNumber(v);
        } else {
            Boolean leadingZero = (c == C_0);
            Integer intDigits = 0;
            if (c != C_DOT) {
                intDigits = readDigits(10);
            }
            if (leadingZero && intDigits > 1) {
                throw error('Numbers starting with 0 (legacy octal notation) are not supported', startPos);
            }
            if (leadingZero && intDigits == 1 && pos < n && cs[pos] == C_UNDERSCORE) {
                throw error('Invalid position of the _ numeric separator', pos);
            }
            if (pos < n && cs[pos] == C_DOT) {
                pos++;
                readDigits(10);
            }
            if (pos < n && (cs[pos] == 101 || cs[pos] == 69)) {
                pos++;
                if (pos < n && (cs[pos] == 43 || cs[pos] == 45)) {
                    pos++;
                }
                if (readDigits(10) == 0) {
                    throw error('Invalid exponent in a number', startPos);
                }
            }
            String clean = src.substring(startPos, pos).replace('_', '');
            if (clean.startsWith('.')) {
                clean = '0' + clean;
            }
            clean = clean.replace('.e', '.0e').replace('.E', '.0E');
            if (clean.endsWith('.')) {
                clean = clean + '0';
            }
            t.num = normalizeNumber(Decimal.valueOf(clean));
        }
        if (pos < n && cs[pos] == 110) {
            throw error('BigInt literals are not supported', startPos);
        }
        if (pos < n && (isIdStart(cs[pos]) || (cs[pos] >= C_0 && cs[pos] <= C_9))) {
            throw error('A name or digit cannot follow a number directly', pos);
        }
        t.text = src.substring(startPos, pos);
    }

    /** Integer if the value is a whole number in Integer range, otherwise Decimal. */
    public static Object normalizeNumber(Decimal d) {
        if (d.abs() <= 2147483647 && d == d.setScale(0, RoundingMode.DOWN)) {
            return d.intValue();
        }
        return d;
    }

    private Integer readHex(Integer count) {
        Integer v = 0;
        for (Integer i = 0; i < count; i++) {
            if (pos >= n || digitValue(cs[pos]) >= 16) {
                throw error('Invalid hexadecimal digits in an escape sequence', pos);
            }
            v = v * 16 + digitValue(cs[pos]);
            pos++;
        }
        return v;
    }

    private void addCodePoint(List<Integer> out, Integer cp) {
        if (cp > 65535) {
            Integer v = cp - 65536;
            out.add(55296 + (v / 1024));
            out.add(56320 + Math.mod(v, 1024));
        } else {
            out.add(cp);
        }
    }

    /** Reads one escape sequence, starting just after the backslash. */
    private void readEscape(List<Integer> out) {
        if (pos >= n) {
            throw error('Unterminated escape sequence', pos);
        }
        Integer c = cs[pos];
        if (c == 110) {
            out.add(10);
            pos++;
        } else if (c == 116) {
            out.add(9);
            pos++;
        } else if (c == 114) {
            out.add(13);
            pos++;
        } else if (c == 98) {
            out.add(8);
            pos++;
        } else if (c == 102) {
            out.add(12);
            pos++;
        } else if (c == 118) {
            out.add(11);
            pos++;
        } else if (c == C_0 && !(pos + 1 < n && cs[pos + 1] >= C_0 && cs[pos + 1] <= C_9)) {
            out.add(0);
            pos++;
        } else if (c >= C_0 && c <= C_9) {
            throw error('Octal escapes are not supported', pos);
        } else if (c == 120) {
            pos++;
            out.add(readHex(2));
        } else if (c == 117) {
            pos++;
            if (pos < n && cs[pos] == C_LBRACE) {
                pos++;
                Integer cp = 0;
                Integer digits = 0;
                while (pos < n && cs[pos] != C_RBRACE) {
                    if (digitValue(cs[pos]) >= 16) {
                        throw error('Invalid hexadecimal digits in an escape sequence', pos);
                    }
                    cp = cp * 16 + digitValue(cs[pos]);
                    digits++;
                    if (cp > 1114111) {
                        throw error('Code point is too large', pos);
                    }
                    pos++;
                }
                if (pos >= n || digits == 0) {
                    throw error('Invalid hexadecimal digits in an escape sequence', pos);
                }
                pos++;
                addCodePoint(out, cp);
            } else {
                out.add(readHex(4));
            }
        } else if (isLineTerminator(c)) {
            consumeLineTerminator();
        } else {
            out.add(c);
            pos++;
        }
    }

    private void readString(Token t, Integer quote) {
        Integer startPos = pos;
        pos++;
        List<Integer> out = new List<Integer>();
        while (true) {
            if (pos >= n) {
                throw error('Unterminated string', startPos);
            }
            Integer c = cs[pos];
            if (c == quote) {
                pos++;
                break;
            }
            if (c == C_BACKSLASH) {
                pos++;
                readEscape(out);
            } else if (c == C_LF || c == C_CR) {
                throw error('Unterminated string', startPos);
            } else {
                out.add(c);
                pos++;
            }
        }
        t.kind = STR;
        t.text = String.fromCharArray(out);
    }

    /** Reads one text part of a template literal, starting just after ` or }. */
    private void readTemplate(Token t) {
        Integer startPos = t.startPos;
        t.kind = TEMPLATE;
        List<Integer> cooked = new List<Integer>();
        List<Integer> raw = new List<Integer>();
        while (true) {
            if (pos >= n) {
                throw error('Unterminated template literal', startPos);
            }
            Integer c = cs[pos];
            if (c == C_BACKTICK) {
                pos++;
                t.tail = true;
                break;
            }
            if (c == C_DOLLAR && pos + 1 < n && cs[pos + 1] == C_LBRACE) {
                pos += 2;
                braceStack.add(true);
                break;
            }
            if (c == C_BACKSLASH) {
                Integer escStart = pos;
                pos++;
                readEscape(cooked);
                for (Integer i = escStart; i < pos; i++) {
                    Integer r = cs[i];
                    if (r == C_CR) {
                        raw.add(C_LF);
                        if (i + 1 < pos && cs[i + 1] == C_LF) {
                            i++;
                        }
                    } else {
                        raw.add(r);
                    }
                }
            } else if (c == C_CR) {
                cooked.add(C_LF);
                raw.add(C_LF);
                consumeLineTerminator();
            } else {
                if (isLineTerminator(c)) {
                    pos++;
                    newline();
                } else {
                    pos++;
                }
                cooked.add(c);
                raw.add(c);
            }
        }
        t.text = String.fromCharArray(cooked);
        t.raw = String.fromCharArray(raw);
    }

    private void readPunct(Token t) {
        t.kind = PUNCT;
        for (Integer len = 4; len >= 1; len--) {
            if (pos + len > n) {
                continue;
            }
            String s = src.substring(pos, pos + len);
            Boolean hit = (len == 4 && PUNCT4.contains(s)) || (len == 3 && PUNCT3.contains(s)) ||
                (len == 2 && PUNCT2.contains(s)) || (len == 1 && PUNCT1.contains(s));
            if (!hit) {
                continue;
            }
            // The ?. in `a?.5:b` is split into ? and .5
            if (s.equals('?.') && pos + 2 < n && cs[pos + 2] >= C_0 && cs[pos + 2] <= C_9) {
                continue;
            }
            pos += len;
            t.text = s;
            if (s.equals('{')) {
                braceStack.add(false);
            } else if (s.equals('}') && !braceStack.isEmpty()) {
                braceStack.remove(braceStack.size() - 1);
            }
            return;
        }
        throw error('Invalid character "' + src.substring(pos, pos + 1) + '"', pos);
    }
}
