#!/usr/bin/env python3
#
# Merge changes of upstream files into our copies of these files.
#
# Usage: sync_copies.py <old upstream commit> <new upstream commit>
#
# The files for Oracle mode are often copies of upstream files with some
# changes.  For each of them this does a three-way merge of the upstream file in
# the old commit, the upstream file in the new commit, and our copy in the
# working tree.  git does the merge, and where that isn't possible, conflict
# markers are left in the copy.  Files that upstream added, or that upstream
# removed while we still have a copy, are only listed.
#
# See UPSTREAM at the top of the tree.
#
# src/tools/sync_copies.py

import os
import re
import subprocess
import sys

# directories with copies, and the strings to replace in file names and content
DIRS = [
    ('src/pl/plpgsql/', 'src/pl/plisql/',
     [('plpgsql', 'plisql'), ('PLpgSQL', 'PLiSQL'), ('PLPGSQL', 'PLISQL'),
      ('PL/pgSQL', 'PL/iSQL')]),
    ('src/interfaces/ecpg/test/', 'src/interfaces/ecpg/oracle_test/', []),
    ('src/test/', 'src/oracle_test/', []),
]

# single files, with the strings to replace in the content
GIST = 'contrib/btree_gist/btree_%s.c'
ORA_GIST = 'contrib/ora_btree_gist/btree_%s.c'
FILES = [
    ('src/backend/parser/gram.y', 'src/backend/oracle_parser/ora_gram.y', []),
    ('src/backend/parser/scan.l', 'src/backend/oracle_parser/ora_scan.l', []),
    ('src/include/parser/kwlist.h',
     'src/include/oracle_parser/ora_kwlist.h', []),
    ('src/fe_utils/psqlscan.l', 'src/oracle_fe_utils/ora_psqlscan.l', []),
    ('src/bin/psql/psqlscanslash.l', 'src/bin/psql/ora_psqlscanslash.l', []),
    ('contrib/btree_gist/btree_utils_num.h',
     'contrib/ora_btree_gist/btree_utils_num.h', []),
    ('contrib/btree_gist/btree_utils_num.c',
     'contrib/ora_btree_gist/btree_utils_num.c', []),
    ('contrib/btree_gist/btree_utils_var.c',
     'contrib/ora_btree_gist/btree_utils_var.c', []),
    (GIST % 'ts', ORA_GIST % 'timestamp', []),
    (GIST % 'interval', ORA_GIST % 'interval', []),
    (GIST % 'interval', ORA_GIST % 'dsinterval',
     [('gbt_intv', 'gbt_dsintv'), ('interval_', 'dsinterval_')]),
    (GIST % 'interval', ORA_GIST % 'yminterval',
     [('gbt_intv', 'gbt_ymintv'), ('interval_', 'yminterval_')]),
    (GIST % 'float4', ORA_GIST % 'binary_float',
     [('gbt_float4', 'gbt_binary_float'),
      ('float4_dist', 'binary_float_dist')]),
    (GIST % 'float8', ORA_GIST % 'binary_double',
     [('gbt_float8', 'gbt_binary_double'),
      ('float8_dist', 'binary_double_dist')]),
    (GIST % 'numeric', ORA_GIST % 'number', [('gbt_numeric', 'gbt_number')]),
]


def git(*args, data=None, env=None, ok=(0,)):
    res = subprocess.run(['git', *args], input=data, env=env,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if res.returncode not in ok:
        sys.exit('git %s failed: %s' % (args[0], res.stderr.decode()))
    return res.stdout


def files_of(commit):
    """path -> blob, for the files of a commit"""
    files = {}
    for line in git('ls-tree', '-r', '-z', commit).decode().split('\0'):
        if line:
            meta, path = line.split('\t', 1)
            files[path] = meta.split()[2]
    return files


def replace(text, strings):
    for old, new in strings:
        text = text.replace(old.encode(), new.encode())
    return text


def copies_of(path):
    """our copies of an upstream file, with the strings to replace"""
    for old, new, strings in DIRS:
        if path.startswith(old):
            name = new + path[len(old):]
            yield replace(name.encode(), strings).decode(), strings
            break
    for old, new, strings in FILES:
        if path == old:
            yield new, strings
    # tests of contrib and of the other languages, as in sql/ivy_hstore.sql
    dirname, name = os.path.split(path)
    copy = os.path.join(dirname, 'ivy_' + name)
    if os.path.basename(dirname) in ('sql', 'expected', 'specs') and \
       os.path.exists(copy):
        yield copy, []


def make_commit(entries, message, *parent):
    """a commit with the given files only, without touching our index"""
    index = git('rev-parse', '--git-path', 'sync-index').decode().strip()
    env = dict(os.environ, GIT_INDEX_FILE=index)
    try:
        git('update-index', '--index-info', data=''.join(
            '100644 %s\t%s\n' % (blob, path)
            for path, blob in entries).encode(), env=env)
        tree = git('write-tree', env=env).decode().strip()
    finally:
        if os.path.exists(index):
            os.unlink(index)
    return git('commit-tree', tree, '-m', message, *parent).decode().strip()


def store(data):
    return git('hash-object', '-w', '--stdin', data=data).decode().strip()


def main():
    if len(sys.argv) != 3:
        sys.exit('usage: sync_copies.py <old upstream commit> '
                 '<new upstream commit>')
    os.chdir(git('rev-parse', '--show-toplevel').decode().strip())
    old, new = files_of(sys.argv[1]), files_of(sys.argv[2])

    base, theirs, ours = [], [], []
    for path in sorted(old.keys() | new.keys()):
        if old.get(path) == new.get(path):
            continue
        for copy, strings in copies_of(path):
            if path not in old:
                if os.path.isdir(os.path.dirname(os.path.dirname(copy))) and \
                   not os.path.exists(copy):
                    print('added upstream:   %s' % path)
                continue
            if not os.path.exists(copy):
                continue
            if path not in new:
                print('removed upstream: %s, we have %s' % (path, copy))
                continue
            for entries, blob in ((base, old[path]), (theirs, new[path])):
                if strings:
                    blob = store(replace(git('cat-file', 'blob', blob),
                                         strings))
                entries.append((copy, blob))
            with open(copy, 'rb') as f:
                ours.append((copy, store(f.read())))

    parent = make_commit(base, 'base')
    our_commit = make_commit(ours, 'copies', '-p', parent)
    their_commit = make_commit(theirs, 'upstream', '-p', parent)

    # The first line is the resulting tree, then come the files with conflicts
    out = git('-c', 'merge.conflictStyle=diff3', 'merge-tree', '--write-tree',
              '--name-only', '--no-messages', our_commit, their_commit,
              ok=(0, 1)).decode().split('\n')
    merged = files_of(out[0])
    conflicts = set(filter(None, out[1:]))

    changed = 0
    for copy, blob in ours:
        if merged[copy] == blob:
            continue
        data = git('cat-file', 'blob', merged[copy])
        with open(copy, 'wb') as f:
            f.write(data)
        changed += 1
        if copy in conflicts:
            print('conflicts:        %s (%d)' %
                  (copy, len(re.findall(rb'^<<<<<<< ', data, re.M))))
    print('%d copies changed, %d of them with conflicts' %
          (changed, len(conflicts)))


if __name__ == '__main__':
    main()
