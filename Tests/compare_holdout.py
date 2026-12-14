"""比较独立标注和 88 自动项目，所有时间均为原片秒。"""
import argparse
import hashlib
import json
from urllib.parse import unquote, urlparse
from collections import Counter
from pathlib import Path


def overlap(a, b):
    return max(0, min(a['end'], b['end']) - max(a['start'], b['start']))


def compare(reference, project, tolerance=0.30, fraction=0.50):
    points = [dict(row) for row in reference['rows'] if row['kind'] == '比赛']
    clips = []
    scan = project.get('timelineEventScan', {})
    for i, item in enumerate(project['edit']['rallies'], 1):
        hint = item.get('scoreAdvice') or {}
        valid = (hint.get('scanID') is not None and hint.get('scanID') == scan.get('scorePassID')
                 and hint.get('gap') == project.get('rallyGap')
                 and hint.get('region') == project['edit']['scoreboard'].get('sourceRegion')
                 and all(hint.get(k) == item[k] for k in ('start', 'end')))
        visual = hint.get('visual') if valid and not hint['conflict'] else None
        clips.append(dict(id=i, start=item['start'], end=item['end'], included=item['included'],
                          analyzed=valid, prediction={'left': 'N', 'right': 'F'}.get(visual),
                          reason=hint.get('reason', '') if valid else '', refs=[]))
    for point in points:
        duration = point['end'] - point['start']
        if duration <= 0:
            raise ValueError('无效的参照时段')
        hits = [clip for clip in clips if overlap(point, clip) >= fraction * duration]
        point['matches'] = [clip['id'] for clip in hits]
        for clip in hits:
            clip['refs'].append(point['id'])
    for point in points:
        hits = [clips[i-1] for i in point['matches']]
        partial = [c for c in clips if overlap(point, c) > 0]
        point['parts'] = [c['id'] for c in partial]
        point['scoreCheck'] = ''
        point['selected'] = any(c['included'] for c in partial)
        # 同一分两端都在候选中，只有一个中间切点，不把两段拼成命中。
        split = (len(partial) == 2 and all(len(c['refs']) <= 1 for c in partial)
                 and all(not c['refs'] or c['refs'] == [point['id']] for c in partial)
                 and abs(partial[0]['end'] - partial[1]['start']) < 0.005
                 and partial[0]['start'] <= point['start'] + tolerance
                 and partial[1]['end'] >= point['end'] - tolerance
                 and all(overlap(point, c) > tolerance for c in partial))
        if split:
            point['result'] = '被拆分'
            continue
        if not hits:
            point['result'] = '仅覆盖部分' if partial else '漏检'
        elif len(hits) > 1:
            point['result'] = '重复或拆分'
        elif len(hits[0]['refs']) > 1:
            point['result'] = '合并'
        else:
            clip = hits[0]
            left = max(0, clip['start']-point['start'])
            right = max(0, point['end']-clip['end'])
            point.update(head=round(left, 3), tail=round(right, 3), prediction=clip['prediction'])
            point['result'] = ('首尾截断' if min(left, right) > tolerance else
                               '截头' if left > tolerance else '截尾' if right > tolerance else '完整')
            if point['result'] == '完整' and clip['prediction']:
                if point['winner'] and point['confidence'] in ('中', '高'):
                    point['scoreCheck'] = '相符' if point['winner'] == clip['prediction'] else '相反'
                else:
                    point['scoreCheck'] = '参照不足'
    for clip in clips:
        clip['overlaps'] = [p['id'] for p in points if clip['id'] in p['parts']]
        if len(clip['refs']) > 1:
            clip['result'] = '合并'
        elif clip['refs']:
            clip['result'] = next(p['result'] for p in points if p['id'] == clip['refs'][0])
        elif clip['end'] <= reference['warmup'][1]:
            clip['result'] = '热身'
        elif any(overlap(clip, p) > 0 for p in points):
            clip['result'] = '零碎覆盖'
        elif any(overlap(clip, p) > 0 for p in reference['rows'] if p['kind'] != '比赛'):
            clip['result'] = '疑似重发或中断'
        else:
            clip['result'] = '非比赛时段'
    return dict(points=points, clips=clips, summary=dict(
        points=Counter(p['result'] for p in points),
        clips=Counter(c['result'] for c in clips),
        games={g: Counter(p['result'] for p in points if p['game'] == g)
               for g in sorted(set(p['game'] for p in points))},
        selected_complete=sum(p['result'] == '完整' and clips[p['matches'][0]-1]['included'] for p in points),
        analyzed=sum(c['analyzed'] for c in clips),
        suggestions=sum(bool(c['prediction']) for c in clips),
        checked=Counter(p['scoreCheck'] for p in points if p['scoreCheck'])))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('reference', type=Path)
    parser.add_argument('project', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    if args.output.resolve() in (args.reference.resolve(), args.project.resolve()):
        parser.error('结果路径不能覆盖输入')
    reference = json.loads(args.reference.read_text(encoding='utf-8'))
    project = json.loads(args.project.read_text(encoding='utf-8'))
    source = Path(unquote(urlparse(project['source']).path))
    digest = hashlib.sha256()
    with source.open('rb') as video:
        for block in iter(lambda: video.read(1024 * 1024), b''):
            digest.update(block)
    if digest.hexdigest() != reference['sourceSHA256']:
        parser.error('原片与独立标注不匹配')
    if args.output.resolve() == source.resolve() or args.output.exists():
        parser.error('请使用新的输出路径')
    report = compare(reference, project)
    with args.output.open('x', encoding='utf-8') as out:
        json.dump(report, out, ensure_ascii=False, indent=2)
    print(json.dumps(report['summary'], ensure_ascii=False, indent=2))
