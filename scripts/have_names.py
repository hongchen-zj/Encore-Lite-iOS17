#!/usr/bin/env python3
"""The names iOS exports, read from the TBDs build_ios17_tbds.py wrote.

  have_names.py build/ios17_tbds_172 > build/have_172.txt

One name per line, as exported (with the leading underscore the Mach-O table has).
"""
import re
import sys
from pathlib import Path


def main():
    names = set()
    for tbd in sorted(Path(sys.argv[1]).glob('*.tbd')):
        text = tbd.read_text(errors='ignore')
        for body in re.findall(r'symbols:\s*\[(.*?)\]', text, re.S):
            names |= set(re.findall(r"'((?:[^']|'')*)'", body))
        for body in re.findall(r'objc-classes:\s*\[(.*?)\]', text, re.S):
            for name in re.findall(r"'((?:[^']|'')*)'", body):
                names |= {'_OBJC_CLASS_$_' + name, '_OBJC_METACLASS_$_' + name}
    sys.stdout.write('\n'.join(sorted(n.replace("''", "'") for n in names)) + '\n')


if __name__ == '__main__':
    main()
