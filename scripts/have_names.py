#!/usr/bin/env python3
"""The names an iOS exports, read from the TBDs build_ios17_tbds.py wrote.

  have_names.py build/ios17_tbds_172 build/ios17_tbds > build/have_172.txt

With two folders: the names the first exports and the second does not, i.e. what a newer iOS
adds and our library therefore exports a second time. One name per line, as exported (with the
leading underscore the Mach-O table has).
"""
import re
import sys
from pathlib import Path


def names(folder):
    out = set()
    for tbd in sorted(Path(folder).glob('*.tbd')):
        text = tbd.read_text(errors='ignore')
        for body in re.findall(r'symbols:\s*\[(.*?)\]', text, re.S):
            out |= set(re.findall(r"'((?:[^']|'')*)'", body))
        for body in re.findall(r'objc-classes:\s*\[(.*?)\]', text, re.S):
            for name in re.findall(r"'((?:[^']|'')*)'", body):
                out |= {'_OBJC_CLASS_$_' + name, '_OBJC_METACLASS_$_' + name}
    return {n.replace("''", "'") for n in out}


def main():
    names_ = names(sys.argv[1])
    if len(sys.argv) > 2:
        names_ -= names(sys.argv[2])
    sys.stdout.write('\n'.join(sorted(names_)) + '\n')


if __name__ == '__main__':
    main()
