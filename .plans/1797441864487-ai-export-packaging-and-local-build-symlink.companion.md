# prompt: Appimage and XDG_BIN_HOME recommendations

``` json
{ "harness": "opencode", "session": "ses_d80299ff2ffehATzOWOpuAM1pY", "message": "msg_27fd7951a0017XVUYzmSe23X5d", "time": "2026-12-16T17:12:44.588Z" }
```

Evaluate providing appimage for linux, scoop for windows, and brew taps for macos, that include/install the dependencies (sqlite, gitleaks, desert ant, ...) that we need for the full-featured experience. Also consider it for agent-detect as well. Also, consider snap and nix as stretch goals.

Also have it so that local builds always add a symlink inside XDG_BIN_HOME to our local build, if there isn't an entry in XDG_BIN_HOME already.

Write a plan and companion.
