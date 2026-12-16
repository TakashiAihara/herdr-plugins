" Write the note on every change, in insert mode too, so the pane can be closed at any
" moment without losing what was typed. No fsync: the page cache is enough for a note,
" and it spares the disk a sync per keystroke. Errors (the file changed on disk, a full
" disk) are not silenced, so a refused write shows on screen instead of losing edits.
set nofsync
autocmd TextChanged,TextChangedI <buffer> silent update
