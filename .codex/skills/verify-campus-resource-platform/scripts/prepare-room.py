"""Legacy room helper disabled in favor of the guarded fixture lifecycle."""

import sys


def main() -> None:
    print(
        "prepare-room.py is disabled. Use fixture-prepare.ps1 with an owned "
        "verification state and explicit -AllowDatabaseWrites authorization.",
        file=sys.stderr,
    )
    raise SystemExit(1)


if __name__ == "__main__":
    main()
