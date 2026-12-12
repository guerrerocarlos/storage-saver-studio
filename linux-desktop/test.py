"""Exercise the installed Linux application under xvfb-run with a disposable profile."""
import os
import runpy
import sys
import time
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from PyQt6.QtTest import QTest

studio = runpy.run_path("/usr/bin/storage-saver-studio")
sample = Path("web/samples/1500534623283-312aade485b7.jpg").absolute()
original = sample.read_bytes()


def evaluate(script):
    result = []
    window.page.runJavaScript(script, result.append)
    for _ in range(500):
        if result:
            return result[0]
        QTest.qWait(10)
    raise AssertionError(script)


def until(condition, timeout=30):
    limit = time.monotonic() + timeout
    while time.monotonic() < limit:
        if condition():
            return
        QTest.qWait(100)
    print(evaluate("[document.title, document.querySelector('#toast').innerText, document.getElementById('name').innerText]"))
    raise AssertionError(condition)


with TemporaryDirectory() as temp:
    for key in ["HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME"]:
        os.environ[key] = temp
    app = studio["QApplication"]([sys.argv[0]])
    app.setApplicationName("StudioTest")
    profile = studio["QWebEngineProfile"]("StudioTest", app)
    guard = studio["OfflineOnly"](profile)
    profile.setUrlRequestInterceptor(guard)
    window = studio["Studio"](profile, [str(sample)])
    window.show()
    window.activateWindow()
    QTest.qWait(1500)
    print(evaluate("navigator.userAgent"), window.pending)
    until(lambda: evaluate("document.getElementById('name').textContent") == sample.name)
    until(lambda: evaluate("document.querySelector('#dimensions').textContent"))
    assert evaluate("document.querySelector('#scope').value") == "Histogram"
    assert evaluate("!document.querySelector('#graph').hidden")
    assert evaluate("document.querySelector('#downloadNative').hidden")
    assert evaluate("document.querySelector('#import').title.includes('Ctrl+O')")
    print("Launch and file import passed")
    evaluate("document.querySelector('#settings').click()")
    for kind in ("jpeg", "avif", "ultra", "pq"):
        target = Path(temp) / (kind + (".jpg" if kind in ("jpeg", "ultra") else ".avif"))
        with patch.object(studio["QFileDialog"], "getSaveFileName", return_value=(str(target), "")):
            evaluate(f"""(() => {{
                const selector = document.querySelector('#opt-Format');
                selector.value = '{kind}';
                selector.dispatchEvent(new Event('change'));
                document.querySelector('#export').click();
            }})()""")
            until(lambda: target.is_file() and not window.downloads, 60)
        data = target.read_bytes()
        if kind in ("jpeg", "ultra"):
            assert data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9")
            assert (b"hdrgm:" in data) == (kind == "ultra")
        else:
            assert data[4:12] == b"ftypavif"
            offset = data.index(b"nclx") + 6
            assert int.from_bytes(data[offset:offset + 2], "big") == (16 if kind == "pq" else 13)
        print(kind, len(data), "bytes")
    assert sample.read_bytes() == original
    window.close()
    until(lambda: not window.isVisible())
    print("Linux export and close passed")
