#!/usr/bin/env python3
"""Sign in with ChatGPT so translation can use your plan. Opens your browser."""

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from translator.chatgpt_auth import ChatGPTAuth  # noqa: E402
from translator.interfaces import SetupError  # noqa: E402
from translator.translate import ChatGPTTranslator  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--sign-out", action="store_true", help="revoke and delete the tokens")
    group.add_argument("--forget", action="store_true",
                       help="sign out and forget this account, to switch to another")
    args = parser.parse_args()
    auth = ChatGPTAuth()
    try:
        if args.sign_out or args.forget:
            confirmed = auth.sign_out(forget=args.forget)
            print("Signed out." if confirmed else
                  "Tokens deleted here, but OpenAI did not confirm the revocation. "
                  "Disconnect the app under ChatGPT > Settings.")
            return 0
        print("Continue with ChatGPT in the browser window that opens. Keep the app name as is, "
              "and allow use of your plan.")
        email = auth.sign_in()
        print(f"Signed in{f' as {email}' if email else ''}.")
        translator = ChatGPTTranslator(auth)
        print("Models on this account: " + ", ".join(m["slug"] for m in translator.catalog()))
        print(f"Will translate with {translator.model} (reasoning effort: "
              f"{translator.effort or 'model default'}).")
        return 0
    except SetupError as error:
        print(error, file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
