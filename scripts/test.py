#!/usr/bin/env python3
"""Builds and runs the tests in two groups, so that a change can be checked in about a minute.

    scripts/test.py quick                  after each change: every test file that takes under about 5 seconds; opens no windows
    scripts/test.py slow                   once at the end: the files in Tests/slow-tests.txt and those that open windows
    scripts/test.py all                    both
    scripts/test.py PrintLayoutTests ...   only these test files

`swift test` still runs everything too. This runs the built tests in several processes, without waiting for SwiftPM's lock.
A run is judged by its results line. Some runs crash after it: the test process quits while the geometry kernel is still at work
on a part nobody waits for (the app waits for that before it quits). That is mentioned, and doesn't count as a failure.
"""
import os, re, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PRODUCTS = f'{REPO}/.build/out/Products/Debug'
MODULES = ('Dimensions', 'CADKernel', 'CADCore', 'CADStress', 'DimensionsMCP')
OPENS_WINDOWS = re.compile(r'makeKeyAndOrderFront|orderFront|\.activate\(')


def test_files():
    """{'Dimensions/AddBoltTests': source} of every file with tests in it."""
    found = {}
    for module in MODULES:
        folder = f'{REPO}/Tests/{module}Tests'
        for name in sorted(os.listdir(folder)):
            if not name.endswith('.swift'): continue
            source = open(f'{folder}/{name}').read()
            if '@Test' in source: found[f'{module}/{name[:-6]}'] = source
    return found


def slow_list():
    """The names in Tests/slow-tests.txt, and which of them must run with nothing beside them."""
    lines = [l.split('#')[0].split() for l in open(f'{REPO}/Tests/slow-tests.txt')]
    return {l[0] for l in lines if l}, {l[0] for l in lines if len(l) > 1 and l[1] == 'alone'}


def suites(source):
    return set(re.findall(r'^(?:@\w+(?:\([^\n]*\))?\s+)*(?:final |private |fileprivate )*(?:struct|class|actor|enum|extension) (\w+)', source, re.M))


def run(module, files, found, tools, width):
    """Runs the files of one module in one process. True if they passed."""
    names = sorted(set().union(*(suites(found[f]) for f in files)))
    bundle = f'{PRODUCTS}/{module}Tests.xctest/Contents/MacOS/{module}Tests'
    platform = f'{tools}/Platforms/MacOSX.platform/Developer'
    env = {**os.environ, 'SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH': str(width),
           'DYLD_LIBRARY_PATH': f'{PRODUCTS}:{platform}/usr/lib',
           'DYLD_FRAMEWORK_PATH': f'{platform}/Library/Frameworks:{platform}/Library/PrivateFrameworks'}
    if any(f.endswith('/ManyTabsTests') for f in files): env['SCREEN_TESTS'] = '1'
    command = [f'{tools}/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper', '--test-bundle-path', bundle,
               '--filter', rf'^{module}Tests\.({"|".join(names)})(/|$)', '--experimental-maximum-parallelization-width', str(width),
               bundle, '--testing-library', 'swift-testing']
    label = files[0] if len(files) == 1 else f'{module}, {len(files)} files'
    began = time.time()
    try:
        p = subprocess.run(command, cwd=REPO, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace', timeout=1800)
        out, code = re.sub(r'\x1b\[[0-9;]*m', '', p.stdout), p.returncode
    except subprocess.TimeoutExpired:
        out, code = '', 'stopped after 30 minutes'
    total = re.search(r'Test run with (\d+) tests? .*?(passed|failed)', out)
    good = bool(total) and total[2] == 'passed' and int(total[1]) > 0
    lines = [f'{"passed" if good else "FAILED"}  {label}: {total[1] if total else "no"} tests, {time.time() - began:.0f} s']
    if good and code != 0: lines.append('        (crashed while quitting, after its last test)')
    if not good:
        lines += ['        ' + l.strip()[:300] for l in out.splitlines() if 'recorded an issue' in l][:12]
        if not total: lines += [f'        no results line, exit {code}'] + ['        ' + l[:300] for l in out.splitlines()[-4:]]
    print('\n'.join(lines), flush=True)
    return good


def main():
    asked = sys.argv[1:]
    if not asked or asked[0].startswith('-'): sys.exit(__doc__)
    found = test_files()
    slow, alone = slow_list()
    windows = {f for f, source in found.items() if OPENS_WINDOWS.search(source)}
    gone = sorted((slow | alone) - set(found))
    if gone: print('Not there any more, take them out of Tests/slow-tests.txt:', ', '.join(gone))
    slow &= set(found)
    alone = (alone | windows) & set(found)
    if asked == ['quick']: files = set(found) - slow - windows
    elif asked == ['slow']: files = slow | windows
    elif asked == ['all']: files = set(found)
    else:
        files = {f for f in found for a in asked if f.split('/')[1] == a}
        missing = [a for a in asked if not any(f.split('/')[1] == a for f in files)]
        if missing: sys.exit(f'No test file named {", ".join(missing)}')

    began = time.time()
    built = subprocess.run(['swift', 'build', '--build-tests'], cwd=REPO, capture_output=True, text=True)
    if built.returncode:
        sys.exit('\n'.join(l[:300] for l in (built.stdout + built.stderr).splitlines() if 'error:' in l) or built.stderr[-2000:])
    print(f'built in {time.time() - began:.0f} s', flush=True)
    tools = subprocess.run(['xcode-select', '-p'], capture_output=True, text=True, check=True).stdout.strip()

    # The quick files share a few processes. The slow ones get one each, two at a time: they need much memory.
    # What opens windows, or measures time or memory, runs last with nothing beside it.
    quick_jobs, slow_jobs = [], [(f.split('/')[0], [f], 2) for f in sorted((files & slow) - alone)]
    for module in MODULES:
        some = sorted(f for f in files - slow - alone if f.startswith(module + '/'))
        parts = 3 if module == 'Dimensions' else 1
        quick_jobs += [(module, some[i::parts], 2) for i in range(parts) if some[i::parts]]
    results = []
    for jobs, at_once in ((quick_jobs, 4), (slow_jobs, 2), ([(f.split('/')[0], [f], 1) for f in sorted(files & alone)], 1)):
        with ThreadPoolExecutor(at_once) as pool:
            results += pool.map(lambda j: run(j[0], j[1], found, tools, j[2]), jobs)
    bad = results.count(False)
    print(f'{"ALL PASSED" if not bad else f"{bad} OF {len(results)} RUNS FAILED"}, {len(files)} test files, {time.time() - began:.0f} s with the build')
    sys.exit(1 if bad else 0)


main()
