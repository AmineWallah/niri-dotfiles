
## System files (not stowed)

Fontconfig rule so kitty treats CozetteVector as monospace:

    sudo cp ~/dotfiles/system/etc/fonts/conf.d/50-cozette-mono.conf /etc/fonts/conf.d/
    sudo fc-cache -fv
