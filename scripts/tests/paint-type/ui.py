# SPDX-License-Identifier: MPL-2.0
"""Wait for a native reply or activate a control in one paint.type process."""
import argparse
import time

import pyatspi


def descendants(node):
    yield node
    for index in range(node.childCount):
        child = node.getChildAtIndex(index)
        if child:
            yield from descendants(child)


def matches(node, operation, label):
    if operation == "click":
        return node.name == label and node.getRole() == pyatspi.ROLE_PUSH_BUTTON
    if node.name == label:
        return True
    if "Text" in node.get_interfaces():
        text = node.queryText()
        return text.getText(0, text.characterCount) == label
    return False


def interact(pid, operation, label):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        for app in pyatspi.Registry.getDesktop(0):
            if not app or app.get_process_id() != pid:
                continue
            for node in descendants(app):
                if matches(node, operation, label):
                    if operation == "click" and not node.queryAction().doAction(0):
                        raise RuntimeError(f"Could not activate {label!r}")
                    print(f"{operation}: {label}", flush=True)
                    return
        time.sleep(0.15)
    raise TimeoutError(f"PID {pid} timed out waiting for {label!r}")


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("pid", type=int)
parser.add_argument("operation", choices=("click", "wait"))
parser.add_argument("label")
args = parser.parse_args()
interact(args.pid, args.operation, args.label)
