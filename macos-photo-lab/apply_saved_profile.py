#!/usr/bin/env python3
"""Apply a saved Photo Lab PIPELINE_PRESET.json to individual RAW files."""
import argparse,json
from pathlib import Path
from worker import render_selected
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--preset",type=Path,required=True)
    p.add_argument("--source",type=Path,nargs="+",required=True)
    p.add_argument("--out",type=Path,required=True,help="new output directory")
    a=p.parse_args()
    preset=json.loads(a.preset.read_text())
    sources=[s.resolve(strict=True) for s in a.source]
    if len({s.stem.casefold() for s in sources})!=len(sources):p.error("duplicate source stems; apply separately")
    a.out.mkdir(parents=True,exist_ok=False)
    for s in sources:
        print(json.dumps(render_selected(s,preset,a.out/s.stem)),flush=True)
if __name__=="__main__":main()
