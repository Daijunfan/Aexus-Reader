#!/bin/bash
# Real-file integration QA. All builds and generated workbooks are isolated.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
MODE=${1:-all}
case "$MODE" in all|fixtures|cli) ;; *) echo 'Usage: qa-member.sh [all|fixtures|cli] [output-directory]' >&2; exit 64;; esac
CONFIG=${AEXUS_QA_CONFIGURATION:-debug}
case "$CONFIG" in debug|release) ;; *) echo 'AEXUS_QA_CONFIGURATION must be debug or release' >&2; exit 64;; esac
WORK=${2:-$(mktemp -d "${TMPDIR:-/tmp}/aexus-xmind-qa.XXXXXXXX")}
mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
echo "QA artifacts: $WORK"
python3 - "$WORK" <<'PY'
import json, pathlib, sys, zipfile, uuid
out = pathlib.Path(sys.argv[1])
def ident(name): return uuid.uuid5(uuid.NAMESPACE_URL, 'aexus-qa/' + name).hex
def topic(key, title, children=(), **kwargs):
    d = {'id': ident(key), 'class': 'topic', 'title': title, **kwargs}
    if children: d['children'] = {'attached': list(children)}
    return d
def archive(name, sheets, extra=None):
    content = json.dumps(sheets, ensure_ascii=False, separators=(',', ':')).encode()
    files = {'content.json': content, 'metadata.json': b'{"creator":{"name":"Aexus QA","version":"1.0"}}'}
    if extra: files.update(extra)
    files['manifest.json'] = json.dumps({'file-entries': {p: {} for p in files}}).encode()
    with zipfile.ZipFile(out / name, 'w', zipfile.ZIP_DEFLATED) as z:
        for p, data in files.items(): z.writestr(p, data)
    with zipfile.ZipFile(out / name) as z: assert z.testzip() is None
def sheet(key, name, root, **kwargs):
    return {'id': ident(key), 'class': 'sheet', 'title': name, 'rootTopic': root, **kwargs}
small = topic('root', '产品路线图 🚀', [
    topic('design', 'Design & research', [topic('interviews', '访谈 — 日本語'), topic('prototype', 'Prototype <review>')],
          structureClass='org.xmind.ui.logic.right', labels=['design', 'priority'],
          notes={'plain': {'content': 'Multiline notes\nSecond line'}}, markers=[{'markerId': 'priority-1'}]),
    topic('build', 'Build', [topic('native', 'Native Swift 6'), topic('ipc', 'Local IPC')], structureClass='org.xmind.ui.org-chart.down'),
    topic('launch', 'Launch', href='https://example.com')
], structureClass='org.xmind.ui.map.unbalanced', **{'qa-unknown-root': {'retain': True}})
small['children']['detached'] = [topic('free', 'Floating note', position={'x': 1024, 'y': 300})]
small['boundaries'] = [{'id': ident('boundary'), 'range': '(0,1)', 'title': 'Build phase'}]
small['children']['summary'] = [topic('summary-topic', 'Project plan')]
small['summaries'] = [{'id': ident('summary'), 'range': '(0,1)', 'topicId': ident('summary-topic')}]
relationships = [{'id': ident('relationship'), 'end1Id': ident('design'), 'end2Id': ident('build'), 'title': 'depends on'}]
archive('mixed.xmind', [sheet('sheet1', 'Mixed structures', small, relationships=relationships, **{'qa-unknown-sheet': ['preserve', 42]}),
                       sheet('sheet2', '第二页', topic('second-root', 'Second sheet'))],
        {'resources/qa.txt': b'opaque-resource\x00\xff\n'})
branches = []
for i in range(100):
    leaves = [topic(f'leaf-{i}-{j}', f'Topic {i:03d}.{j:02d} — 数据 / local') for j in range(49 if i < 99 else 48)]
    branches.append(topic(f'branch-{i}', f'Branch {i:03d}', leaves,
        structureClass=['org.xmind.ui.logic.right','org.xmind.ui.logic.left','org.xmind.ui.org-chart.down','org.xmind.ui.map.unbalanced'][i % 4]))
large = topic('large-root', 'Five thousand topics', branches, structureClass='org.xmind.ui.map.unbalanced')
def count(t): return 1 + sum(count(c) for v in t.get('children', {}).values() for c in v)
assert count(large) == 5000
archive('large-5000.xmind', [sheet('large-sheet', '5000 nodes', large)])
deep = topic('deep-199', 'Level 199')
for i in range(198, -1, -1): deep = topic(f'deep-{i}', f'Level {i}', [deep])
archive('deep-200.xmind', [sheet('deep-sheet', 'Deep nesting', deep)])
legacy_content = '''<?xml version="1.0" encoding="UTF-8" standalone="no"?>
<xmap-content xmlns="urn:xmind:xmap:xmlns:content:2.0" version="2.0">
 <sheet id="legacy-sheet"><title>Legacy 8</title><topic id="legacy-root" structure-class="org.xmind.ui.map.unbalanced">
 <title>旧格式 &amp; XML</title><children><topics type="attached"><topic id="legacy-child"><title>Child</title></topic></topics></children>
 </topic></sheet></xmap-content>'''
with zipfile.ZipFile(out / 'legacy-8.xmind', 'w', zipfile.ZIP_DEFLATED) as z:
    z.writestr('content.xml', legacy_content)
    z.writestr('META-INF/manifest.xml', '<manifest xmlns="urn:xmind:xmap:xmlns:manifest:1.0"><file-entry full-path="content.xml" media-type="text/xml"/></manifest>')
print('Generated real ZIP fixtures: mixed, 5000 nodes, deep 200, legacy XML')
PY
if [[ "$MODE" == fixtures ]]; then exit 0; fi
cd "$ROOT"
export AEXUS_QA_FIXTURES="$WORK"
TEST_STATUS=0
if [[ "$MODE" == all ]]; then
    swift test -c "$CONFIG" --filter XmindCoreTests --scratch-path "$WORK/build" --jobs "${AEXUS_QA_JOBS:-2}" 2>&1 | tee "$WORK/swift-test.log" || TEST_STATUS=$?
fi
swift build -c "$CONFIG" --scratch-path "$WORK/build" --jobs "${AEXUS_QA_JOBS:-2}" --product aexus-xmind 2>&1 | tee "$WORK/cli-build.log"
CLI="$WORK/build/$CONFIG/aexus-xmind"
test -x "$CLI"
"$CLI" --help | tee "$WORK/cli-help.log"
"$CLI" validate "$WORK/mixed.xmind" | tee "$WORK/validate-mixed.log"
"$CLI" info "$WORK/large-5000.xmind" --json > "$WORK/large-info.json"
"$CLI" list "$WORK/large-5000.xmind" --json > "$WORK/large-list.json"
"$CLI" layout "$WORK/large-5000.xmind" --json > "$WORK/large-layout.json"
"$CLI" new "$WORK/cli-edit.xmind" --title 'QA Root 🚀' --force
"$CLI" add "$WORK/cli-edit.xmind" --parent root --title 'QA Child 日本語'
"$CLI" list "$WORK/cli-edit.xmind" --json > "$WORK/cli-edit-list.json"
CHILD_ID=$(python3 - "$WORK/cli-edit-list.json" <<'PY'
import json, sys
def find(v):
    if isinstance(v, dict):
        if v.get('title') == 'QA Child 日本語' and v.get('id'): return v['id']
        for x in v.values():
            if found := find(x): return found
    elif isinstance(v, list):
        for x in v:
            if found := find(x): return found
data = json.load(open(sys.argv[1]))
result = find(data)
if not result: raise SystemExit('CLI list JSON did not contain added node')
print(result)
PY
)
"$CLI" rename "$WORK/cli-edit.xmind" --id "$CHILD_ID" --title 'QA Renamed'
"$CLI" search "$WORK/cli-edit.xmind" --query 'QA Renamed' | tee "$WORK/cli-search.log"
"$CLI" list "$WORK/cli-edit.xmind" --json > "$WORK/cli-renamed.json"
"$CLI" remove "$WORK/cli-edit.xmind" --id "$CHILD_ID"
"$CLI" list "$WORK/cli-edit.xmind" --json > "$WORK/cli-removed.json"
"$CLI" validate "$WORK/cli-edit.xmind"
for format in svg pdf png markdown opml mermaid json; do
    "$CLI" export "$WORK/mixed.xmind" --format "$format" --output "$WORK/export.$format"
    test -s "$WORK/export.$format"
done
python3 - "$WORK" <<'PY'
import json, pathlib, sys, zipfile, xml.etree.ElementTree as ET
p = pathlib.Path(sys.argv[1])
for name in ['large-info.json','large-list.json','large-layout.json','export.json']:
    assert json.loads((p / name).read_text()), name
info = json.loads((p / 'large-info.json').read_text())
rows = json.loads((p / 'large-list.json').read_text())
layout = json.loads((p / 'large-layout.json').read_text())
assert info['topicCount'] == 5000, info
assert len(rows) == 5000 and len({row['id'] for row in rows}) == 5000
assert len(layout['frames']) == 5000 and len(layout['edges']) == 4999
assert {row['id'] for row in rows} == {frame['id'] for frame in layout['frames']}
renamed = json.loads((p / 'cli-renamed.json').read_text())
removed = json.loads((p / 'cli-removed.json').read_text())
assert 'QA Renamed' in json.dumps(renamed, ensure_ascii=False)
assert 'QA Renamed' not in json.dumps(removed, ensure_ascii=False)
with zipfile.ZipFile(p / 'cli-edit.xmind') as z:
    assert z.testzip() is None
    assert 'content.json' in z.namelist()
    assert 'QA Root' in z.read('content.json').decode()
assert ET.parse(p / 'export.svg').getroot().tag.endswith('svg')
assert ET.parse(p / 'export.opml').getroot().tag.endswith('opml')
assert (p / 'export.pdf').read_bytes().startswith(b'%PDF-')
assert (p / 'export.png').read_bytes().startswith(b'\x89PNG\r\n\x1a\n')
assert '产品路线图' in (p / 'export.markdown').read_text()
assert (p / 'export.mermaid').read_text().strip()
print('CLI smoke: real archive mutation, 5000-node layout JSON, and all seven export signatures passed')
PY
echo "QA complete; logs and artifacts: $WORK; Swift test exit status: $TEST_STATUS"
exit "$TEST_STATUS"
