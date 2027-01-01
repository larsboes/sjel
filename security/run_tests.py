"""Run every test of this folder, one test class per task, in several processes.

Most of the time goes to short git commands in temporary repositories, which wait for each other in a single process.
`python -m unittest discover -s .` runs the same tests one after another.
"""

import io
import sys
import unittest
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
WORKERS = 6


def cases(suite: unittest.TestSuite):
    for item in suite:
        if isinstance(item, unittest.TestSuite):
            yield from cases(item)
        else:
            yield item


def run(name: str) -> tuple[int, int, bool, str]:
    """Runs one class, or one module that failed to load. Returns its counts, its success and its report."""
    report = io.StringIO()
    suite = unittest.defaultTestLoader.loadTestsFromName(name)
    result = unittest.TextTestRunner(stream=report, buffer=True).run(suite)
    return (
        result.testsRun,
        len(result.skipped),
        result.wasSuccessful(),
        report.getvalue(),
    )


def main() -> int:
    sys.path.insert(0, str(HERE))
    loader = unittest.TestLoader()
    found = list(cases(loader.discover(str(HERE))))
    if loader.errors:
        print("\n".join(loader.errors), file=sys.stderr)
        return 1
    names = list(
        dict.fromkeys(f"{type(c).__module__}.{type(c).__qualname__}" for c in found)
    )
    try:
        pool = ProcessPoolExecutor(WORKERS)
    except PermissionError:
        # Some Linux sandboxes deny the shared semaphores used by process pools.
        print(
            "Process pool unavailable. Running each class in sequence.", file=sys.stderr
        )
        results = [run(name) for name in names]
    else:
        with pool:
            results = list(pool.map(run, names))
    for _, _, passed, report in results:
        if not passed:
            print(report, file=sys.stderr)
    ran = sum(result[0] for result in results)
    print(f"Ran {ran} of {len(found)} tests, {sum(r[1] for r in results)} skipped")
    return 0 if ran == len(found) and all(r[2] for r in results) else 1


if __name__ == "__main__":
    sys.exit(main())
