# secrets.md

Local application of the bevry-vibes skills [secrets.md](https://github.com/bevry-vibes/skills/blob/main/secrets.md) — see the upstream [local tweaks pattern](https://github.com/bevry-vibes/skills#local-tweaks-pattern).

## this project's tweaks

- **`KAGI_SESSION` may be read from the user's logged-in Kagi browser session for this project.** The user explicitly authorized this one token. Use it only to authenticate `ai-export --kagi`; never print, log, write to a file, commit, or otherwise persist its value.
- When Kagi's session cookie is HttpOnly and browse cannot expose it, only the Kagi session cookie row (the current `assistant_session` cookie or the legacy `kagi_session` cookie) may be decrypted using the browser's own safe-storage key. `scripts/kagi-session` is the sanctioned reader; it validates the token and prints it only through a non-terminal `--print`. Do not read any other cookie, secret, or browser profile data.
