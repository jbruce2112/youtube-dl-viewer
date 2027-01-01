"""Temporary edits to a throwaway copy of the source, so the apps open on the wanted screen without touching the mouse."""
import json, sys
from pathlib import Path
root = Path(sys.argv[1]); first = next(r["id"] for r in json.loads((Path(__file__).parent / "library.json").read_text())["videos"] if r["title"].startswith("The Smashing Pumpkins - 1979"))
def edit(name, old, new):
    p = root / name; s = p.read_text(); assert s.count(old) == 1, (name, s.count(old)); p.write_text(s.replace(old, new))
edit("Sources/YouTubeDLViewer/LibraryModel.swift", '        if CommandLine.arguments.contains("--rescan"), folderURL != nil {', f'''        if UserDefaults.standard.bool(forKey: "demoDark") {{ NSApp.appearance = NSAppearance(named: .darkAqua) }}
        hostWindow()?.setFrame(NSRect(x: 60, y: 60, width: 1500, height: 900), display: true)
        try? await Task.sleep(for: .seconds(3))
        selection = [{first}]
        try? await Task.sleep(for: .seconds(2))
        playInline(ids: [{first}])
        if CommandLine.arguments.contains("--rescan"), folderURL != nil {{''')
edit("ios/YouTubeDLViewer/RootView.swift", "            await model.startup()\n", f'''            await model.startup()
            if UserDefaults.standard.bool(forKey: "demoDetail") {{
                try? await Task.sleep(for: .seconds(4))
                model.selectedID = {first}
            }}
''')
edit("App/Info.plist", "<string>local.youtubedl.viewer</string>", "<string>local.youtubedl.viewer.demo</string>")
edit("tvos/YouTubeDLViewerTV/YouTubeDLViewerTVApp.swift", "            RootView(model: model)\n", "            RootView(model: model).preferredColorScheme(.dark)\n")
