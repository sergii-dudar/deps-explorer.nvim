# The demo of the import search. Render it with `demo/render.sh import.tape`.
#
# The tape drives the Neovim of this machine with its real config and jdtls. It uses this key:
#   <leader>ji   quick import of the static member under the cursor
Output import.gif

Set Shell "bash"
Set FontFamily "CaskaydiaCove Nerd Font"
Set FontSize 36
Set Width 2560
Set Height 1440
Set Padding 0
Set TypingSpeed 40ms
Set Framerate 30

# Hidden: start the editor with the cursor on `isBlank`, wait for jdtls, load the sources.
Hide
Type "cd $DEMO_PROJECT && clear && nvim -i NONE '+call cursor(7, 21)' src/main/java/com/acme/order/OrderRules.java" Enter
Sleep 30s
Type ":lua require('deps-explorer').load_sources()" Enter
Sleep 8s
Show

# 1. a static method of a library: one candidate, the import line comes at once
Sleep 1500ms
Space
Type "ji"
Sleep 2500ms

# 2. an enum constant of the project
Type "k$"
Sleep 800ms
Space
Type "ji"
Sleep 2500ms

# 3. a constant with many candidates: a menu, the text filters it
Type "5j$h"
Sleep 800ms
Space
Type "ji"
Sleep 1800ms
Type@80ms "StringUtils"
Sleep 1500ms
Enter
Sleep 3s

Hide
Escape
Type ":qa!" Enter
Sleep 2s
