" Write the note on every change (normal mode, typing, the completion menu), so the
" pane can be closed at any moment without losing what was typed.
" writefile() rather than :update / :write: when something else changed the file on
" disk, those stop at a W12 (y/n) prompt that eats the next keystrokes. This pane owns
" the note, so its text wins. A failed write (a full disk) is reported, not silenced.
" No fsync: a sync per keystroke costs the disk and a pane close does not need it.
set nofsync
function! s:Save() abort
  if !&modified
    return
  endif
  try
    if writefile(getline(1, '$'), expand('%:p')) == 0
      setlocal nomodified
      return
    endif
    let l:why = 'writefile failed'
  catch
    let l:why = v:exception
  endtry
  echohl ErrorMsg | echomsg 'workspace-notes: not saved: ' . l:why | echohl None
endfunction
augroup workspace_notes
  autocmd!
  autocmd TextChanged,TextChangedI,TextChangedP,InsertLeave <buffer> call s:Save()
  " The file changes on disk under vim's feet (these writes, or another program): take
  " the disk copy while nothing is typed, keep the buffer (written next) otherwise,
  " and never stop at the W11 prompt.
  autocmd FileChangedShell <buffer> let v:fcs_choice = &modified ? '' : 'reload'
augroup END
