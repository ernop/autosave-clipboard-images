// Clips the saver must not keep (SPEC.md, "Short clips, keys and passwords are
// not saved"). The same rule is in linux-x11/clipboard_storage.py and
// windows/ClipboardStorage.ps1; tests/secret-cases.json holds the cases all
// three must agree on.

// KeePassXC and other password managers offer this type with what they copy.
export const PASSWORD_MANAGER_HINT = 'x-kde-passwordManagerHint';

// No clip this short is kept: typed passwords usually are.
export const LONGEST_SKIPPED = 18;

// Keys, tokens and credentials, anywhere in a clip. Every repetition has an
// upper bound: a clip can be tens of megabytes, and an unbounded run over it
// throws "too much recursion" in GNOME Shell's regular expressions.
const KEYS = [
    /\bsk-[A-Za-z0-9_-]{20}/,                                  // OpenAI, Anthropic
    /\b[rs]k_(?:live|test)_[A-Za-z0-9]{16}/,                   // Stripe
    /\b(?:ghp|gho|ghs|ghu)_[A-Za-z0-9]{30}|github_pat_/,       // GitHub
    /\bglpat-[A-Za-z0-9_-]{20}/,                               // GitLab
    /\bnpm_[A-Za-z0-9]{36}\b|\bpypi-[A-Za-z0-9_-]{50}/,        // npm, PyPI
    /\bAIza[0-9A-Za-z_-]{30}/,                                 // Google API key
    /\bya29\.|(?:^|\s)1\/\/[0-9A-Za-z_-]{20}/,                 // Google OAuth
    /\bAKIA[0-9A-Z]{16}\b/,                                    // AWS key ID
    /\bxox[abprs]-/,                                           // Slack
    /\bSG\.[A-Za-z0-9_-]{16,64}\.[A-Za-z0-9_-]{16}/,           // SendGrid
    /\bhf_[A-Za-z0-9]{30}/,                                    // Hugging Face
    /(?:^|\s)K[0-9]{3}[A-Za-z0-9+/]{27}(?=\s|$)/,              // B2 application key
    /\beyJ[A-Za-z0-9_-]{10,8192}\.[A-Za-z0-9_-]{10,8192}\./,   // JSON web token
    /-----BEGIN [A-Z ]{0,40}PRIVATE KEY/,                      // private keys
    /\b0x[0-9a-fA-F]{64}\b|(?<![A-Za-z0-9])[5KL][1-9A-HJ-NP-Za-km-z]{50,51}(?![A-Za-z0-9])/,  // wallet keys
    /(?:^|\s)[A-Za-z0-9+/]{40,4096}={1,2}(?=\s|$)/,            // base64 keys
    /(?<![A-Za-z0-9+.-])[A-Za-z][A-Za-z0-9+.-]{0,31}:\/\/[^\s/:@]{1,256}:[^\s/@]{1,256}@/,  // a password in a link
    /\b(?:bearer|basic)\s{1,8}[A-Za-z0-9._~+/=-]{16}/i,        // authorization headers
    // A secret's name and its value: password=..., "api_key": "...", SECRET_KEY = ...
    /(?<![A-Za-z])(?:pass|password|passwd|passphrase|pwd|secret(?:[_ -]?key)?|token|api[_ -]?(?:key|secret|token)|access[_ -]?(?:key|token)|private[_ -]?key|client[_ -]?secret|(?:auth|refresh|session)[_ -]?token)(?![A-Za-z])\w{0,20}\W{0,3}[:=]\s{0,16}\S{4}/i,
    /(?<=[a-z0-9])(?:Password|Passwd|Passphrase|Secret|Token)(?![a-z])\w{0,20}\W{0,3}[:=]\s{0,16}\S{4}/,  // the same in camelCase: dbPassword, appSecret
];
const KINDS = [/\p{Lu}/u, /\p{Ll}/u, /[0-9]/, /[^\p{L}0-9]/u];

export function looksSecret(text) {
    const word = text.trim();
    // Counted in characters, not UTF-16 units.
    if (word.length <= 2 * LONGEST_SKIPPED && [...word].length <= LONGEST_SKIPPED)
        return true;
    if (KEYS.some(key => key.test(word)))
        return true;
    // A password: one word mixing three or more kinds of character, unless it
    // is a link, path, email address or file name.
    if (/\s/.test(word) || word.includes('://') || /^www\./i.test(word) || /[/\\]/.test(word) ||
        /^[^@\s]{1,64}@[^@\s]{1,255}\.[A-Za-z]{2,63}$/.test(word) || /\.[A-Za-z]{2,4}$/.test(word))
        return false;
    return KINDS.filter(kind => kind.test(word)).length >= 3;
}
