# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
import json
import sys


if __name__ == "__main__":
    event = json.loads(sys.stdin.buffer.read())
    if event.get("tool_name") == "AskUserQuestion":
        from wfrun.askhook import handle

        result = handle(sys.argv[1], event)
        if result is not None:
            print(json.dumps(result))
