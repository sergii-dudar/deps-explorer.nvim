# The demo of the README. Render it with `demo/render.sh` (it builds the project and sets DEMO_PROJECT).
#
# The tape drives the Neovim of this machine with its real config and jdtls. It uses these keys:
#   <leader>j,   find a file in the dependency sources
#   <leader>j/   grep in the dependency sources
Output demo.gif

Set Shell "bash"
Set FontFamily "CaskaydiaCove Nerd Font"
Set FontSize 36
Set Width 2560
Set Height 1440
Set Padding 0
Set TypingSpeed 40ms
Set Framerate 30

# Hidden: start the editor, wait for jdtls, search all dependencies by default, load the sources.
Hide
Type "cd $DEMO_PROJECT && clear && nvim -i NONE src/main/java/com/acme/order/OrderService.java" Enter
Sleep 30s
Type ":lua require('deps-explorer').setup({ java = { include = {}, ignore = {} } })" Enter
Sleep 1s
Type ":lua require('deps-explorer').load_sources()" Enter
Sleep 8s
Show

# 1. find a file of a library by its name, and open it
Sleep 1500ms
Space
Type "j,"
Sleep 1500ms
Type@80ms "StringUtils"
Sleep 2s
Enter
Sleep 2500ms

# 2. grep the text of an error message in all libraries, and open the line
Space
Type "j/"
Sleep 1200ms
Type@60ms "Expecting actual not to be null"
Sleep 2500ms
Enter
Sleep 3s

Hide
Escape
Type ":qa!" Enter
Sleep 2s
