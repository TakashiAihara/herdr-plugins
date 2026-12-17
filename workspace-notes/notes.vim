" Write the note on every change (normal mode, typing, the completion menu), so the
" pane can be closed at any moment without losing what was typed.
" The write is a temp file renamed over the note: a full disk then leaves the old note
" whole, and a reader never sees a half-written file. :w / :wq / :x take the same path
" (BufWriteCmd), so vim never compares its own stale timestamp with these writes and
" never stops at the W12 (y/n) prompt, which eats the next keystrokes. A failed write
" is reported, not silenced. No fsync: a sync per keystroke costs the disk.
set nofsync
function! s:Write() abort
  let l:path = expand('%:p')
  let l:tmp = l:path . '.tmp'
  try
    " The first write of a note that did not exist goes through vim itself: otherwise
    " vim keeps the buffer marked as a new file, and the next file check stops at W13
    " ("created after editing started"), whose prompt eats the next keystroke.
    if !filereadable(l:path)
      silent write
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
