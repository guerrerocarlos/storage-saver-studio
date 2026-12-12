#!/usr/bin/python3 -I
"""Storage Saver Studio for Linux. Qt owns the window, file access and downloads."""

import sys
from pathlib import Path

from PyQt6.QtCore import QEvent, QSettings, QStandardPaths, Qt, QTimer, QUrl
from PyQt6.QtGui import QColor, QIcon, QKeyEvent, QKeySequence, QShortcut
from PyQt6.QtWebEngineCore import (QWebEngineDownloadRequest, QWebEnginePage,
                                  QWebEngineProfile, QWebEngineSettings,
                                  QWebEngineUrlRequestInterceptor)
from PyQt6.QtWebEngineWidgets import QWebEngineView
from PyQt6.QtWidgets import QApplication, QFileDialog, QMainWindow, QMessageBox

NAME = "Storage Saver Studio"
EDITOR = QUrl.fromLocalFile("/usr/share/storage-saver-studio/index.html")
ICON = "/usr/share/pixmaps/storage-saver-studio.png"


class OfflineOnly(QWebEngineUrlRequestInterceptor):
    def interceptRequest(self, request):
        url = request.requestUrl()
        if url != EDITOR and url.scheme() not in ("blob", "data"):
            request.block(True)


class StudioPage(QWebEnginePage):
    def acceptNavigationRequest(self, url, kind, main_frame):
        return main_frame and url == EDITOR

    def chooseFiles(self, mode, previous, types):
        window = self.parent()
        if window.pending:
            paths, window.pending = window.pending, []
        else:
            paths, _ = QFileDialog.getOpenFileNames(
                window, "Import photos or settings", window.settings.value("importFolder", "")
            )
        if paths:
            window.settings.setValue("importFolder", str(Path(paths[0]).parent))
            window.sources.update(Path(p).resolve() for p in paths)
        return paths


class Studio(QMainWindow):
    def __init__(self, profile, paths=()):
        super().__init__()
        self.setWindowTitle(NAME)
        self.setWindowIcon(QIcon(ICON))
        self.settings = QSettings()
        self.pending = list(paths)
        self.startup_attempts = 0
        self.sources = set()
        self.downloads = {}
        self.closing = False
        self.resize(1360, 850)
        if self.settings.contains("geometry"):
            self.restoreGeometry(self.settings.value("geometry"))
        self.view = QWebEngineView(self)
        self.setCentralWidget(self.view)
        self.view.setContextMenuPolicy(Qt.ContextMenuPolicy.NoContextMenu)
        self.page = StudioPage(profile, self)
        self.view.setPage(self.page)
        self.page.setBackgroundColor(QColor("#111111"))
        attr = QWebEngineSettings.WebAttribute
        self.page.settings().setAttribute(attr.JavascriptCanOpenWindows, False)
        self.page.settings().setAttribute(attr.LocalContentCanAccessRemoteUrls, False)
        self.page.settings().setAttribute(attr.LocalContentCanAccessFileUrls, False)
        self.page.windowCloseRequested.connect(self.finish_close)
        self.page.loadFinished.connect(self.loaded)
        profile.downloadRequested.connect(self.save)
        QShortcut(QKeySequence("Ctrl+Q"), self, activated=self.close)
        QShortcut(QKeySequence("F11"), self, activated=self.fullscreen)
        self.view.load(EDITOR)

    def fullscreen(self):
        if self.isFullScreen():
            self.showNormal()
        else:
            self.showFullScreen()

    def loaded(self, ok):
        if not ok:
            QMessageBox.critical(self, NAME, "Could not open the installed editor.")
            self.finish_close()
        elif self.pending:
            self.wait_for_editor()

    def wait_for_editor(self):
        # Module evaluation decompresses the editor asynchronously after loadFinished.
        self.page.runJavaScript("typeof window.onkeydown === 'function'", self.open_files)

    def open_files(self, ready):
        if not self.pending or self.closing:
            return
        if not ready:
            self.startup_attempts += 1
            if self.startup_attempts < 100:
                QTimer.singleShot(100, self.wait_for_editor)
            else:
                QMessageBox.warning(self, NAME, "The editor did not start. Check your Qt WebEngine installation.")
            return
        # Send the native Open shortcut. chooseFiles supplies real file handles
        # without injecting command-line paths or image data into JavaScript.
        self.view.setFocus()
        for kind in (QEvent.Type.KeyPress, QEvent.Type.KeyRelease):
            QApplication.sendEvent(self.view.focusProxy(), QKeyEvent(
                kind, Qt.Key.Key_O, Qt.KeyboardModifier.ControlModifier, "o"))

    def save(self, request):
        if request.page() != self.page or request.url().scheme() != "blob":
            request.cancel()
            return
        pictures = QStandardPaths.writableLocation(QStandardPaths.StandardLocation.PicturesLocation)
        directory = self.settings.value("saveFolder", pictures or str(Path.home()))
        name = Path(request.suggestedFileName()).name
        while True:
            filename, _ = QFileDialog.getSaveFileName(self, "Save export", str(Path(directory) / name))
            if not filename:
                request.cancel()
                return
            target = Path(filename)
            if target.resolve() not in self.sources and target not in self.downloads.values():
                break
            QMessageBox.warning(self, NAME, "Choose a different name to keep the original or pending export.")
        self.settings.setValue("saveFolder", str(target.parent))
        request.setDownloadDirectory(str(target.parent))
        request.setDownloadFileName(target.name)
        self.downloads[request] = target
        request.stateChanged.connect(self.download_state)
        request.accept()

    def download_state(self, state):
        status = QWebEngineDownloadRequest.DownloadState
        if state in (status.DownloadRequested, status.DownloadInProgress):
            return
        request = self.sender()
        target = self.downloads.pop(request)
        if state == status.DownloadInterrupted:
            QMessageBox.warning(self, "Export failed", request.interruptReasonString())
        elif state == status.DownloadCompleted:
            self.setWindowTitle(f"{NAME} — Saved {target.name}")

    def closeEvent(self, event):
        if self.closing:
            self.settings.setValue("geometry", self.saveGeometry())
            event.accept()
            return
        event.ignore()
        if self.downloads:
            QMessageBox.information(self, NAME, "Please wait for the current export to finish.")
        else:
            # Let the editor warn about an encode or unsaved session in progress.
            self.page.triggerAction(QWebEnginePage.WebAction.RequestClose)

    def finish_close(self):
        self.closing = True
        self.close()


def main():
    app = QApplication([sys.argv[0]])
    app.setApplicationName(NAME)
    app.setOrganizationName("Storage Saver Studio")
    app.setDesktopFileName("storage-saver-studio")
    profile = QWebEngineProfile("Studio", app)
    guard = OfflineOnly(profile)
    profile.setUrlRequestInterceptor(guard)
    window = Studio(profile, [str(Path(f).absolute()) for f in sys.argv[1:] if Path(f).is_file()])
    window.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
