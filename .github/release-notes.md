## FreeWinly v1.8.0

Two-phase privilege handling for WinGet user-scope and Admin maintenance tasks:

- **Two-Phase Non-Elevated + Elevated Execution:** When FreeWinly starts non-elevated with both standard and Administrator-required modules enabled (such as `freewinly-trim-ssd`), non-admin modules now run first in the non-elevated context so user-scope WinGet packages (like `MartinStorsjo.LLVM-MinGW.UCRT`) can upgrade cleanly without hitting `ExitCode -1978335107`.
- **Automatic Admin Follow-Up:** Any WinGet package that reports `Requires Admin` (`0x80073d28`) during the non-elevated pass is automatically queued alongside the `RequiresAdmin` modules into the elevated UAC child run, then returns to a single unified summary and `[R]`/`[E]`/`[L]` prompt.
- **Clearer WinGet Notice:** Mapped WinGet exit code `-1978335107` to `"User-scope app (run non-Admin)"` in both `freewinly.ps1` and `modules/freewinly-update-software.ps1`.
