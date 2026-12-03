// Every keyboard shortcut in the app (F1 or Ctrl+/ anywhere), as 2.x.
import { Btn, Dialog, openDialog } from "../kit";

export const shortcutGroups: [string, [string, string][]][] = [
  [
    "Everywhere",
    [
      ["F1  or  Ctrl + /", "Show these shortcuts"],
      ["Tab  /  Shift + Tab", "Move between controls"],
      ["Enter  or  Space", "Press the focused button"],
      ["Esc", "Close a dialog or menu"],
    ],
  ],
  [
    "Navigation",
    [
      ["Alt + Left  /  Alt + Right", "Back / forward"],
      ["Mouse back / forward buttons", "Back / forward"],
      ["Ctrl + K  or  Ctrl + P", "Go to a page by name"],
      ["Ctrl + 0", "Home (the bento overview)"],
      ["Ctrl + 1 … 3", "Open Library, Analysis or Crates"],
      ["Ctrl + Tab / Ctrl + Shift + Tab", "Next or previous tab in a hub (also Ctrl + Page Down / Up)"],
      ["Mouse wheel over the tabs", "Switch tabs"],
      ["Right-click a Home tile", "Its links as a menu"],
      ["Ctrl + ,", "Settings"],
    ],
  ],
  [
    "Library",
    [
      ["Click", "Select a song"],
      ["Ctrl + click", "Add or remove a song from the selection"],
      ["Shift + click", "Select a range"],
      ["Double-click  or  Enter", "Open the song’s details"],
      ["Right-click", "Menu: details, crate, analyse online, select all, invert, remove"],
      ["Up / Down", "Move the selection"],
      ["Shift + Up / Down", "Grow the selection"],
      ["Page Up / Page Down  ·  Home / End", "Jump through the list"],
      ["Shift + Home / End", "Select to the top / bottom"],
      ["Ctrl + A", "Select all songs in this view"],
      ["Ctrl + I", "Invert the selection"],
      ["Esc", "Clear the selection"],
      ["Delete", "Remove the selected songs from the library (asks first)"],
      ["Ctrl + F", "Search"],
    ],
  ],
];

export function showShortcuts() {
  return openDialog((close) => (
    <Dialog title="Keyboard shortcuts" width={608} actions={<Btn kind="text" onClick={() => close()}>Close</Btn>}>
      <div style={{ width: 560 }}>
        {shortcutGroups.map(([group, keys]) => (
          <div key={group}>
            <div className="t-label-small" role="heading" style={{ paddingTop: 12, paddingBottom: 8 }}>{group.toUpperCase()}</div>
            {keys.map(([k, what]) => (
              <div key={k} className="row" style={{ alignItems: "flex-start", padding: "3px 0" }}>
                <div style={{ flex: 5, color: "var(--text)", fontWeight: 600 }}>{k}</div>
                <div style={{ width: 12 }} />
                <div style={{ flex: 6, color: "var(--muted)" }}>{what}</div>
              </div>
            ))}
          </div>
        ))}
      </div>
    </Dialog>
  ));
}
