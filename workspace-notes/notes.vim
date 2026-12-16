" Write the note whenever it changes, and after half a second without typing in insert
" mode, so the pane can be closed at any time.
set updatetime=500
autocmd TextChanged,InsertLeave,CursorHoldI <buffer> silent! update
