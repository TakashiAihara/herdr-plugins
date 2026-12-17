" Write the note on every change (normal mode, typing, the completion menu), so the
" pane can be closed at any moment without losing what was typed.
" The write is a temp file renamed over the note: a full disk then leaves the old note
" whole, and a reader never sees a half-written file (except the first write of a new
" note, below, which vim writes in place). :w / :wq / :x take the same path
" (BufWriteCmd), so vim never compares its own stale timestamp with these writes and
" never stops at the W12 (y/n) prompt, which eats the next keystrokes. A failed write
" is reported, not silenced. No fsync: a sync per keystroke costs the disk.
set nofsync
" Whether vim opened the note as a new file (nothing on disk yet). That mark, not the
" file on disk, decides the first write: the file can appear before the first keystroke.
let b:workspace_notes_new = empty(getftype(expand('%:p')))
function! s:Write() abort
  let l:path = expand('%:p')
  let l:tmp = l:path . '.tmp'
  try
    " The first write of a note vim opened as new goes through vim itself: otherwise vim
    " keeps the buffer marked as new, and the next file check stops at W13 ("created
    " after editing started"), whose prompt eats the next keystroke. write! overwrites a
    " file that appeared since vim opened the note: with 'nocompatible' (any vimrc) a
    " plain write stops at E13 there, and this pane owns the note. s:Write runs inside
    " the autocmds below; in the measurements this write neither re-entered BufWriteCmd
    " nor ran BufWritePre/BufWritePost.
    if b:workspace_notes_new
      silent write!
      let b:workspace_notes_new = 0
      return
    endif
    if writefile(getline(1, '$'), l:tmp) == 0 && rename(l:tmp, l:path) == 0
      setlocal nomodified
      return
    endif
    let l:why = 'write failed'
  catch
    let l:why = v:exception
  endtry

  echohl ErrorMsg | echomsg 'workspace-notes: not saved: ' . l:why | echohl None
endfunction
function! s:Save() abort
  if &modified
    call s:Write()
  endif
endfunction

augroup workspace_notes
  autocmd!
  autocmd TextChanged,TextChangedI,TextChangedP <buffer> call s:Save()
  autocmd BufWriteCmd <buffer> call s:Write()
  " A change on disk is left alone (the next write puts this pane's text back), so
  " there is no W11 prompt and no reload that would cost an undo step.
  autocmd FileChangedShell <buffer> let v:fcs_choice = ''
augroup END
