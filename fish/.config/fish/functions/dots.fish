function dots
    cd ~/dotfiles
    git add -A
    git commit -m "$argv"
    git push
    cd -
end
