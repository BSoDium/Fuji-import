# Widget prototype (throwaway)

A test of whether a WidgetKit widget can work for Fuji Cull without an Xcode project or a paid developer account.
Nothing outside this folder is changed, and the Fuji apps are neither modified nor replaced.

    ./build.sh install     build, copy "Fuji Widget Prototype.app" to ~/Applications, register the widget
    ./update-counts.sh     recount and redraw the counter (manual: nothing runs in the background)
    ./uninstall.sh         remove all of it from the Mac

Then: right-click the desktop, Edit Widgets, search "Fuji".

To drop the idea: run `./uninstall.sh`, then delete the branch `experiment/widget-prototype`.

## Shortcuts taken

- `counts.py` does the counting, because the sandboxed widget can't list the Nextcloud photo folder. In a real
  version Fuji Cull would write the numbers itself whenever they change.
- The widget reads them through a sandbox "temporary exception". A real version would use an app group.
- Signed with a free Apple Development certificate: fine on the Mac that built it, not something to ship to others.

A gallery widget (photo thumbnails) is not attempted: it would need the app to write small thumbnails for the widget.
