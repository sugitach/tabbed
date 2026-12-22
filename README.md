### windows are better 
# tabbed

https://github.com/user-attachments/assets/8b628294-754c-44bd-9088-425cc25b8098

```sh
brew trust --cask zimengxiong/tools/tabbed
brew tap ZimengXiong/tools
brew install --cask tabbed
xattr -dr com.apple.quarantine /Applications/Tabbed.app
```
on first launch, grant **System Settings -> Privacy & Security -> Accessibility**

hold ⌘ while dragging windows to create tab groups

use kb shortcuts alt+1...n to switch between tabs, and alt+tab to cycle between tabs. configure other bindings in ~/.config/tabbed.toml. a config is created for you on first launch

to temporarily hide all tab strips, check **Hide All Tabbed Tabs** in the menu bar menu, or set key combinations under `[keybindings]` and choose **Reload Configuration**:

```toml
hide_tabs_hold = "ctrl+alt"            # hidden while held down; a key such as "ctrl+alt+h" also works
hide_tabs_toggle = "ctrl+alt+shift+h"  # toggles the menu item
```

[Development history](DEVELOPMENT_HISTORY.md)
