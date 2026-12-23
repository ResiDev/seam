# Keys

Every key seam maps, in the buffers it owns. Keep this in step with the code.

## Anywhere

| Key | Does |
|---|---|
| `:Seam` | open the tree in its own tab page; when it is open on that repo, its tab as it was |
| `:Seam debug` | write what it knows to `stdpath('state')/seam-debug.txt` |
| `:Seam reviews` | seam on the repo, the reviews float over it, as `gr` |
| `:Seam review` `:Seam review <file>` | seam on a review's own screen, that review the active one: the file given, else the repo's newest open review. `:Seam` with a path ending `.reviews/<name>.json` does the same |
| `q` | close seam |
| `R` | ask the source again for everything shown |
| `gf` `gd` | that place in your own code: the tab you opened seam from (if it is gone, another that is not seam's, else a new one), the file in its window, the cursor on the line, centred, the jump in the jumplist. Seam's tab stays as it was. On a row naming a function or contract, its declaration; a file, its first line; a folder, nothing; on a line of code, that line; on a head, what the screen is about |
| `gr` | on the tree, the code and a review, and in their panes: the reviews in a float over the screen, to choose the active one, start one, close one or clear it (A review). The screen under it stays the one it was |
| `1` `2` `3` | with a review chosen, on the tree, the code and the review: the left column's tabs, Tree, Changes and Threads (A review). Until one is chosen they are counts, as ever, and Changes and Threads are dim at the head of the column. With one chosen a digit is a count only after a count already begun (`41j`), so no count starts with `1` `2` `3` there. In the pane beside the tree or the code they are always counts |
| `gh` | on the code and on a review's list or thread: the tree (seam's home), as `1`, whether a review is chosen or not. `gt` and `gT` are left to Vim, the next and previous tab page. In a pane, the right side of any screen, seam maps no `gh`: it is left to Vim and to your own keys, as `gl` is everywhere |

## From your code

In any buffer of the repo, on a name. Seam opens on its repo (indexing it first when it has no index or an old one), or comes to its tab, and `gf` there goes back to the buffer. The word names a contract declared in the file, else one the file uses, else the only one of that name; for calls and called_by, a function, component or class the same way, local ones too, else the function the cursor is in.

| Command | Suggested key | Does |
|---|---|---|
| `:SeamHere` `:SeamHere overview` | `<leader>kk` | the tree, its cursor on that function or contract where it lives (a contract that is no function, its file), the folders and file down to it opened. Several of that name and none here, or nothing: the tree's `/` holding the word. One the filter hides says so, and searches |
| `:SeamHere page` | `<leader>kp` | as `overview`, the pane on its Map; a repo type, its Map in the pane, the tree's cursor on its file. Several or nothing: the tree's `/` holding the word |
| `:SeamHere calls` | `<leader>kc` | the code screen on that function, the tree on its row under it; several, the tree's `/` holding the word |
| `:SeamHere called_by` | `<leader>kC` | the tree on that function's row, the pane on its Map; several, the tree's `/` holding the word |
| `:SeamHere types` | | the tree, its pane on the Types view of the repo type that word names, the tree's cursor on the file you asked from; otherwise the tree's `/` holding the word |
| `:SeamShow <target>` | | seam on the place a link names: `src/store.ts:save@Map`, `type:Card@Types`, `src/billing/@Map/library` (SPEC.md, From a link). One that does not resolve says why, the tree's `/` holding its name |
| `:Seam` | `<leader>ko` | seam on the repo, as it was when it is open |
| `:Seam!` | `<leader>kr` | index the repo again |

The index is also made again on its own. Each time seam is opened or come back to, git is asked what changed; a file it names that was written since the index was started is not in the index as it is, and a new one not at all, so the index is made again behind the screens: treesitter's, in a file of its own, only the files written since read again. Until it is whole the screens are as they were; then the index and what git said are put in place and drawn together, once, the tree's cursor and open rows and the code screen's place carried to where the same function now is. The TypeScript server's types of the new index are asked for after that and wait on nothing: they take some seconds, and the screen shown is drawn again when they land, with no line said. Until then a function has the types it had, if it is on the line it was on. Meanwhile, when the range shown is one git has not answered for yet (a range just picked, a review just chosen), no change is drawn, and every status line starts by saying so for as long as it lasts, `no changes shown yet · indexing again, 2 files newer than the index…` (`design/mocks/status-waiting.png`); `gc` on a tree with nothing to show says the same, and a line says it when it starts and `indexed again in 0.4 s` when it lands. `vim.g.seam_reindex = false` leaves the index to `:Seam!`.

The keys are not mapped by seam; the suggested ones are in the author's config.

### The view you came from (prototype)

Asked to, opening seam from a buffer outside seam's tab holds that buffer: `require('seam').show(target, { from = buf })` (a thread's links), `show(target, { hold = true })`, or `here` and `:Seam` with `vim.g.seam_hold = true`. Opened from outside any other way, it lets go and the tab goes. Held, it is one more tab after seam's, named by the buffer's `b:seam_name`, else its file. The pane's window shows the buffer itself, its own keys and options; seam maps nothing in it. One at a time, the last arrived from; from seam's own tab nothing changes.

| Key | Does |
|---|---|
| `<Tab>` | on the tree or the code, to that tab and away again, as the other tabs |
| `<C-w>l` | from the tree or the code, into the buffer held |
| `<C-w>h` | from it, back to the tree or the code |

## The tree

Folders, files, what each file declares at its top in the file's order (its functions, types and constants, those `f` `t` `v` have on), and what each function or value calls, opened a level at a time in the order first written. On the left; the pane beside it shows the row under the cursor. Its left column carries the range's git signs (from HEAD to the working tree until the filter picks another start, named in the head when it is not HEAD): `+` new, `~` changed, `_` gone, a folder or file `~` when anything under it changed and `+` when it is new; a function or file gone keeps its row, struck through, where it was. A row with a sign ends with the lines the range added to it and took from it, `+12` `-3`, in two columns at the tree's right edge: a function's, type's or value's own, a file's, a folder's the sum of its files; its open threads before them, one mark: those yours to answer, `󰇮 n`, and with none of those the ones waiting on the agent, `󱡯 n` (the shapes a thread's move has in a review). A name from another file is underlined; from another package, underlined in that package's hue, its row with the package's bar. A call already open above it (recursion) is dim and does not open.

The status line says where you are on the left, and on the right only the keys that act there, each key lit with its word, in three groups: the row │ the pane │ seam. A narrow window drops keys from the end, seam's group first, then the pane's. When the range has changes, `gc` and `]c [c` lead the row's group and take the room of `h` and `/`, which stay in `?`, and `D` ends the pane's group, with what its next press does. While the changes are read (`gc`) the row's group is what they need: `D` `o`, `x` on a file, `s` `F` `gc`; the order of the list is named in the head alone. With the diff on, the status line starts `only the changes` or `whole file, changes lit`, with `+ old lines` after it while they are shown, and `D` and `o` lead the row's group.

The bar over the tree starts with the left column's tabs, `1 Tree  2 Changes  3 Threads`, the two a review adds dim until one is chosen. With a review chosen (`gr`, A review) the head names it after the trail with its open threads counted, `● title  󰇮 2  󱡯 5  (gr)`, yours to answer and waiting on the agent; with none chosen and open ones in `.reviews/`, `reviews: 1 open  (gr)`. A function's, a file's or a folder's row ends `󰇮 n` when it holds threads yours to answer, else `󱡯 n` for those waiting on the agent, and the pane's head says why the row changed: each goal of the review its lines are in, its number and title, then its groups, or `changed, in no goal of this review`.

| Key | Does |
|---|---|
| `j` `k` | move; the pane follows the row |
| `l` | open the row: a folder, a file's functions, a function's calls; on an open row, its first row |
| `h` | close an open row; on a closed one, the row it hangs from |
| `-` `+` | fold the whole tree a layer at a time. `-` closes the innermost layer with anything open: the calls open under functions, then every file, then every folder with no open folder in it, then the folders those are in, up to the top. `+` opens the outermost: every folder shown closed, one level a press, then, once none is, every file. The row under the cursor stays where it is in the window; when it is folded away, the cursor goes to what it was in. A function's calls have no end, so only `l` opens them. |
| `zM` `zR` | every folder and file closed, or open. While the changes are read (`gc`), those of the list |
| `f` `t` `v` | what a file lists, in the tree and in the pane's Outline and Code: its functions, its types, its constants, each on or off for the session; all three at first. With `f` alone on, the Outline is every function's signature and nothing else. A type is in the code's type colour and does not open, a value is plain and opens to what it calls, as a function does. The bar over the tree lights the keys that are on, `f t v  e  #`, each in the colour its names have in code; anything but all three, the status line's left says what is on, `types · constants`. While the changes are read (`gc`), what a changed file opens to, a new one too; and with fewer than all three, or `e`, the files in which none of it changed are one closed row at the end of their part, `▸ 13 files, no types changed`, tests and files that are not TypeScript too; `l` opens it to those files, each with all of its code, `h` closes it, and `+` and `zR` leave it closed: `t` alone and `+` is every type the range changed, in its file |
| `e` | a file's exports only, there too, whichever of `f` `t` `v` are on, or all it declares again; a function's calls stay all of them. The status line's left ends `exports only` |
| `s` | the order: by folder, most used first, built from most first. The sorted orders are one list, no folders or files: every function, type and value the files list, as `f` `t` `v` `e` have them, the most used, or the one built from most, first, the tree's order between equals; each name with its file after it, dim, and its two counts, used by and built from, the one it sorts by lit; the tree wider while it shows. A function's used by is the functions and values calling it, its built from those it calls, each once; a value's used by the functions and values naming it, its built from what it calls; a type's used by the functions, values and types naming it, its built from blank; tests and a file's top don't count, and the filter is kept. A function or value opens to its calls, sorted the same way. The cursor stays on its row; from a file, on the file's first name in the list, from a folder on the list's first; back in the tree, a name's file is opened. While the changes are read (`gc`), the list or the files in their folders. It is on the bar over the tree beside `#`, lit in a sorted order |
| `#` | in the tree's own order, every row's two counts, used by and built from, or none again, for the session; a file's or folder's are what outside it calls into it or names its values and types, and what outside it it calls. Lit on the bar over the tree when the rows have their counts; in a sorted order it does nothing, the list always having them |
| `<Tab>` | the pane's next tab: Code, Outline, Types, Map, Tests, those the row has; a file and a folder have an Outline and no Types. Tests is the tests that call a function, or each function of a file, those it is only reached or set up by after them, and what no test reaches; with the diff on, the tests that changed, `o` for all of them. A test is its titles, whole, on as many rows as they need; in the pane `l` opens it, its code or its diff under it, and `J` goes to it. The one chosen stays as the cursor moves, and a row without it (a folder has no Code) shows the first it has; a test file, and a folder of the tests in `gc`, opens on Tests whatever is chosen for code, and keeps the tab chosen on it apart; on the code screen, where Code and Types are the only tabs, the tab you were on there |
| `o` `<S-Tab>` | the same view another way. With the diff on, Code, Outline and Types with the old lines too, unnumbered on red over the new ones, or without them again. Else the view's next display, named after its tabs: Map folder, type, library (no library on a type); the others have one. The display chosen stays for its view. `<S-Tab>` is the same key, which some terminals, as some on Windows, keep for themselves (`:checkhealth seam` says how to tell) |
| `D` | the diff, for the whole session and both screens: how much of the code it is drawn on, each press the next of three. **Only the changes**: each run of unchanged lines folded to `⋯ 12 lines unchanged`, three kept beside a change. **The whole file**, the changes lit in it. Then off. The diff is the same in both: what is new on green, the words changed on a line lit stronger, and at the end of a line how many old lines went there, `−4`, with something in their place or not. The old lines themselves are on `o`, and go with the next `D`. The code screen's left is always whole, so there `D` is on or off. Code that only moved left or right, or was only wrapped into lines differently, counts as unchanged. The pane stays on the line you were reading. The status line says which is shown and what the next press does. With nothing to draw it says why, there and in the status line: `nothing changed from HEAD to the working tree, F picks the range`, or `no git repository here` |
| `<M-j>` `<M-k>` | scroll the pane half a screen, the cursor staying in the tree |
| `gc` | the changes to read, only what changed of each in the pane (`D` for its whole file). Every changed file once, in parts: the code first; then tests; the files that are not TypeScript, which the tree has no rows for; those a tool writes; and last those where only comments or blank lines changed. Each part has its files in their folders, all open, as the tree has them (`h` `-` `zM` fold them); a folder has the lines changed in it and in the pane its files of that part alone, and is ticked when all of them are read. `l` opens a file to its changed functions, a function to the tests that changed with it, a test file to its changed tests. `tests` at a row's end says how the code changed is tested: `none`, no test reaches it (`none for 2`, two of its functions), `3 changed` or `3 new`, the tests that changed with it, `same`, it is tested and no test near it changed, `comment`, only what is said of the function changed; on a test file, what it lost first: `2 gone`, `1 skipped`, `fewer checks`. The bar says how many are read, `2 of 73 read`, and how many the filter hides. `s` shows each part's files one after another instead, that with the most lines changed times functions calling in on top, and back; the choice stays for the session. `F` then `f` picks since when; with nothing changed, as when an agent committed all of it, the list says so with those keys. `gc` again: the tree and the pane as they were, the cursor on the file read last |
| `x` | the row's file is read: `✓`, dim, and on to the next that is not. On one read, not read again. Kept on disk and by what the file was and is: it holds in the next session, and is gone once the file or the start of the range changes. On any changed file's row, in the list or the tree |
| `]c` `[c` | the next and previous row that changed, round the ends |
| `L` `H` | the next and previous file's row among those shown, round the ends; a count goes that many (`3L`). With `gc`, every changed file in turn, its diff in the pane, of a test file what its changed tests say |
| `C` | with a review chosen: each row its Changes cover ends with the sections that do, `§1·3`, dim, and a changed row with none is one the review does not speak of; off again. Lit in the bar after `#` while on (`design/mocks/tree-covered.png`) |
| `/` | search the names: a float over the tree of every function, file and repo type it holds, the most used first; typing narrows it, fuzzily. `<C-n>` `<C-p>` `<Down>` `<Up>` move, `<CR>` shows the one picked where it lives, its folders and file opened; a type, its Types view in the pane, the tree's cursor where it was, until it moves; `<Esc>` `<C-c>` close it, nothing changed |
| `J` | the code screen on the row's function, type or file; `K` there comes back to this row |
| `gu` | walk the row's uses, a function's, a value's or a type's: the code screen on the first, as `gu` there, `K` back to this row. Nothing uses it, or a file's or folder's row: said, nothing opened. In `?` |
| `F` | the filter: what the tree shows, and the range of changes. Files it hides from contracts leave the tree; a function's calls follow built from |
| `S` | the next source, when there are several |
| `R` | read the index again |
| `gf` `gd` | in your own code: on a function's row, its declaration; on a file's, its first line; on a folder, nothing; on the head or the pane's head, the row's |
| `gb` | with a review active, back to the review's screen as you left it; with none, nothing |
| `gr` `1` `2` `3` | the reviews, and with one chosen the tabs, as anywhere: `2` Changes on the first chunk in the row's function, file or folder, `3` Threads on the first thread in its file |
| `]g` `[g` | with a review chosen, its next or previous goal lit, round the ends: a goal is a section of the review that has chunks, numbered as the review numbers them. The rows its chunks touch are lit and the rest dim, the folders and files down to them opened, the cursor on the first; the bar over the tree says which, `2/4`, and its title |
| `]G` `[G` | the next or previous claim lit, a group of the goal, on into the next goal: `2/4 › 1/3` |
| `go` | only the lit goal's rows and the folders over them, and back; with none lit, the first goal. The status line starts `only goal 2` |
| `<Esc>` | no goal lit, every row as it was |
| `<CR>` | on a row a chunk of the review touches: the review on that chunk, in its section's list (A review), the lit goal's chunk when the row has several. On any other row, nothing |
| `?` | every key on the screen in a float with a prompt, grouped: this row, folding, the pane, the tree, the review on the tree, seam. Typing keeps the keys whose words have all that is typed, `fold`, `next change`, or a key's own name, the best first; `<C-n>` `<C-p>` `<Down>` `<Up>` move, `<CR>` presses the one selected (its foot says which key) where the cursor was; `?` or `<Esc>` close it. The same words are each key's description in Neovim, so which-key shows them after `g` `z` `]` `[` |
| `q` | close seam |

## The pane

Beside the tree: what the row is and where, its tabs, Code, Outline, Types and Map, those it has, the one shown lit (`design/mocks/keys-tree-a.png`, its Changed tab now the diff on `D`), and the view. On the code screen they are the tabs of the name under the cursor, or of the code on the left, which has its Map in place of Code.

- **Code**: a function from its doc comment to its end, a file whole, a type's declaration, with line numbers, each call in it underlined where it lives, as in the tree, and over each declaration, on a row that is no line of the code, who uses it, `used by createWorkspace, ReaderInput, readerCitation and 14 more` (tests left out, as in the tree's counts; nothing said when no code here uses it, as of a route). A folder has no Code. With fewer than all of the tree's `f` `t` `v` on, or with `e`, a file has only its declarations of those kinds, each whole, and the first row says which, as the Outline's does; a function's, type's or value's own row is always its own code, and a file that is not TypeScript is always whole. **With the diff on** (`D`), on a row the range changed: a function's or type's own lines, a file whole, a folder's changed files one after another, every one of them and each in full (a long one's end is drawn as you scroll to it or `]c` goes on, its last row saying how many files are left), added lines numbered on green, the words changed on each lit stronger, and how many they replaced at a line's end, `−4`, a file gone in its folder's diff its name and how many, a file all new on green too; with the old lines too (`o`), those where they were, unnumbered on red, their words lit too, from codediff (else Vim's own diff). Each unchanged run is folded to `⋯ N lines unchanged` three lines from each change, until `D` again has all of the code; a file of more than 4000 lines is always folded. With only some kinds on, the declarations of those kinds that changed (`D` again: all of them, what changed lit), one gone by its name, `gone  Input`, until `o`; a folder counts its files with none, `2 files with no types changed`. A row gone has Code alone, its lines as they were, all removed. The pane's head says new, signature or body changed, and the types it names that changed.
- **Map**: a function, a folder, a file or a type (from `/`) drawn with what it reaches, in three displays named in the pane's head, the one shown bold (`design/mocks/map9-folder.png`, `map9-type.png`, `map12-libraries.png`). Over each side what it is to the row: `built from` and `used by`, a type's `made by` and `taken by`; a value's used by is the functions and values naming it. Folder and type draw the flow: what the row calls above, each a line, gathered under heads, a line down the left through the heads into the row, written as what it takes → its name → what it gives, and from the middle of its name on down under the row to its callers, gathered the same way, tests dim and last. Nothing is cut: each signature follows its name and a long one goes on under itself, a long object as the names of its fields; an empty row between heads and between the files the calls are in. Any other row past the pane, a long file name and its names in both ways, a long head, goes on right, unwrapped and with no `…`, for `zl` `zh` to scroll to; after a long file name its names keep 30 columns. Folder: each head a folder, each line its file and the line it is declared on (the file once, the lines under it), the name, what it takes, what it gives; a caller its file and the line of its call. Type: the functions in groups by the type they give back, the repo's types first, builtins, then nothing; closed, a group is its names and the type, `loading(), begin()  →  State<Step>`, three names then `+2 more`, `→  nothing`; open, the type over its lines, each line its folder and file, the name, what it takes, `→` and the type. A folder's or a file's flow is the names crossing its edge, those it calls out to above; a type's its makers above, its takers below. Folder opens names only, today's both ways, each side a folder, its files and each file's names after them, an empty row between folders; `T` the signatures. **Too tall for the pane**, no name is left out: whole groups close, the ones with the fewest names first, until it fits the pane less the foot's least share, then any closed one that fits in the rows left opens again, so one group too tall does not close the rest; each side of both ways on its own, as they are centred on the row, the flow's above and below sharing it. A closed group is one line, `▸`, its head and how many names in how many files, `▸ queue/src/  14 names in 3 files`; `l` opens it for the row, and it is not closed again to fit: the pane scrolls; `h` on its head closes it again. **Library**, on a function, a file or a folder: each library the row takes from, a package from outside the repo (`react`, `roughjs`), a head, the most used first, a line down through them into the row (`map13-libraries-grouped.png`). Under it each name taken from it (`useState`, `RoughCanvas`), used most first, tests last: the name once, then the functions using it, the file once and the line each first uses it on, tests dim; a use outside every function names the declaration holding it, `listMessages` of `export const listMessages = query({ … })`, or in a test the test's title, `'counts each day'`, and only a bare statement, `vi.mock(…)`, is `(top level)`; on a function, each name and every line it uses it on. Closed, a library is `▸ react  15 names in 15 files`. A row that takes nothing from a library says so; an index older than format 4 says `:Seam!` indexes it again. Groups close to fit as in the flow. The foot (below) tells the name under the cursor, a call or a caller with the line that calls it in its colours and what that line sits in; on a library's name what the server says of it where it is first used. The status line says the name under the cursor.
- **Outline**: what a file declares at its top, as code: its types, then its constants, then its functions, without the insides of functions: a function as far as its body, one written in a constant as `⋯ 82 lines inside`, so a Convex `query({ args, handler })` shows its `args`; a constant of more than 14 lines its first 8. The first row has the tree's `f` `t` `v` `e`, which choose the kinds here as they do the tree's rows. On the code screen those keys are Vim's own, and the row says what was chosen on the tree when it is not all of it, `only functions, as chosen on the tree`. Who uses each over it, as in Code. On a function or a type, the file it is in, that one lit; on a folder, its files one after another. **With the diff on** (`D`), only the declarations that changed on the outside, folded to the lines that changed, `new` over a new one; under them, by name, what `changed only inside` and what is `gone`. `D` again, all of them, what changed lit, `changed inside` over those that changed only there. A file or folder the range left alone says so and has all of it.
- **Types**: a line a function, what it takes → its name → what it gives, the names in one column, a long one cut with `…`, a type parameter as what it extends, `Readonly<…>` left out, a blank line between. A function: its line, then each type it takes and gives written out under it, its declaration with its doc comment. A type (from `/`): the functions that give it, then those that take it, the type lit, then its declaration. Each fact from the written signature (treesitter), else the TypeScript server's hover; until the server has answered, one dim line says why there are none. **With the diff on**: a function whose signature changed has its line as it was, `-` on red, over its line as it is, `+` on green, a new one its line `+`; each type written out or opened carries its own `+` and `-` lines and `~ changed` by its name.
- **Uses**: on the code screen while a walk of uses is on (`gu`), a tab after the others, shown when the walk starts whatever the cursor is on: `uses of save()   7 in 4 files`, what the filter keeps out after it, then every use by folder and file, tests last and dim: the file once and each line, what the use sits in (a function, a value, the type declaring it; a bare statement at a file's top, the file), and the line as written, the name lit, under them where the pane is narrow, from a little before the name where the line is long. The use the code shows is lit, the pane's cursor on it.
- **More of a type**: on the code screen, `+` on a name in the code and the pane's Types leads with what the TypeScript server says of that name a level further in, the types its hover names spelled out, as an editor's expandable hover does (`design/mocks/told-levels.png`): `the TypeScript server says, 1 level in`, the hover's code in its colours, then what seam shows of the name as ever. `+` again goes a level further while the server has more to say, the last ending `, all of it`; `-` a level back, and at none the pane is on the tab it was on. `asking the TypeScript server` until it says. The level is the name's, wherever it is written in the code, for as long as seam is open; the server is asked only past none. Beside the tree a repo type is told at its three levels at the foot, with `=` (below).
- **The foot**: beside the tree, wherever the pane's cursor rests on a repo function or a repo type, in its Map, Types and Code, a window over the pane's last rows (over its first rows when the cursor is on one of those), at least 15% of it and at most half, in its colours, a rule and an empty row over it, an empty row under, its lines wrapped, tells it in full. A function: its signature as its file writes it, in its colours, comments left out, a destructured parameter's names on one line, and where it lives; where the file does not write what it gives, `→` and what the server says it gives, an object a field a line. A type: where it is declared, how many make and take it, and its declaration as written, in its colours, comments left out, as long as the foot holds, then `⋯ N more lines`. A type from a package or TypeScript's lib (`RoughCanvas`, `ReactNode`), in the code or a signature, the same once the TypeScript server has said where it is: `type in roughjs`, `type in @types/react`, `type in TypeScript’s lib.dom.d.ts`; nothing until then, and nothing without a server. A value no type is written for (`const root = createRoot(…)`), or a package's function (`createRoot`, `useNavigate`): what the server says of it, `const root: Root`, in its colours, a function with the package it is in, a value then its type's declaration, `Root   type in @types/react-dom` (of `A & B`, A where the function that made it writes it). A function's line in Types, off a type's name, is that function. A repo type alias or interface with no type parameters is told at three levels, named at the right of its head, the one shown bold (`design/mocks/foot14-levels.png`): as written; flat, one object, every field it has, the names it uses kept (the server's hover of type-fest's `Simplify`, `{ [K in keyof T]: T[K] } & {}`); in full, every alias spelled out (the same hover at verbosity 1), `| undefined` after a `?:` left out. `=` goes to the next, round, for the session; the server is asked only past as written, `asking the TypeScript server` until it says, and a type it says is no object (a function's) keeps as written alone. It follows the cursor, and goes when the cursor leaves the pane. The code screen has none: its pane tells the name in full, a package type's declaration under a value's type included.

- **A review's words**: with a review chosen (`gr`), Code carries what the review says of the lines shown, here and on the code screen's left: each note, and the prose of each function a chunk is about, marked right of its line's number and shown beside the code as the cursor rests on it (Notes by the line numbers); by a line's number, the envelope of the threads anchored on it, opened with `za` (A review, Writing threads). With the diff on (`D`, which choosing a review turns on) the pane's Code on a function, a type or a file that changed carries the same among the diff's lines: a file all the review says of it, a function or a type what is said of its own lines; a folder's changed files one after another carry none.

Seam maps no key to go into the pane: Vim's own window keys do.

| Key | Does |
|---|---|
| `<Esc>` | back to the tree, or to the code on the code screen |
| `K` | on the code screen, back as there |
| `+` | in the Types view, on a type's name (and on the pane's head when it names one): its declaration as written, under the line it is named on, a bar down its left and its file and line at its top; on a name inside that, the next one nested under it, one level a press. On a function's line, off a name: the function as written, a part a line, the type parameters as written. Hinted only where it acts |
| `-` | close the type the cursor is in, and what was opened inside it, the cursor back on the line naming it; on a function opened as written, close it. What is open stays for the row as long as seam is open |
| `=` | the type at the foot at its next level: as written, flat, in full, round; the choice stays for the session. Hinted, `= flat`, only where the foot tells a type at its levels |
| `]c` `[c` | with the diff on, in Code and Types: the next or previous change, round the ends; in Tests, the next or previous changed test, and each change in one that is open |
| `l` | in the Map, on a closed group, `▸`, open it, for the row, as long as seam is open; on a name, show it in the tree (a type, its Map in the pane) |
| `h` | in the Map, on an open group's head, close it; else, on a type `l` showed, back to the row's Map, the cursor where it was |
| `za` | in the Map, close the group the cursor is in, wherever on it; on a closed one, open it |
| `-` `+` | in the Map, close every group, on every row; `+` opens them again, as many as fit, and pressed again all of them. It holds for the session; a group opened or closed by hand after it stays as you left it |
| `l` `h` `za` | in Tests, open the test under the cursor, `▸`, its code under it, its diff when it changed and the diff is on; close the one the cursor is in, wherever in it; either |
| `-` `+` | in Tests, every test closed, as they are at first, or open, on every row, for the session; one opened or closed by hand after it stays so |
| `s` | in the Map, the groups' order: the most names first, or A to Z, ` · A–Z` in the status line. Their files are A to Z in both |
| `J` | in the Map, the code screen on the function or file under the cursor |
| `J` `<CR>` | in Uses, the walk on the use under the cursor, the cursor back in the code |
| `gu` | walk the uses of what the pane is on, as from the tree or the code |
| `c` | on a line of code, start a thread on it, the composer under the line; in visual mode, on the lines selected (A review, Writing threads). With no review chosen, the reviews float first, and the composer once one is chosen |
| `r` `e` `d` `a` `t` | with a review chosen, on a thread or a line that has one: reply, edit or delete your own message, accept or reopen it, pick its label, as in a review. These five are seam's here whether a review is chosen or not, so Vim's `e` and `t` do not move the cursor |
| `J` `<CR>` | on a thread, it read full-screen in the review; `<Esc>` or `K` there comes back here |
| `za` | with a review chosen, fold or open what is under the cursor: a thread, the thread on the line |
| `zM` `zR` | with a review chosen: every thread folded to its envelope, or open under its code, as in a review's pane |
| `]n` `[n` `zn` | with a review chosen: the next or previous line it says something of, what it says beside the code; its marks hidden or shown (Notes by the line numbers) |
| `]t` `[t` | the next or previous thread in the pane, centred; at the last or the first, nothing |
| `gr` | the reviews, as anywhere; `1` `2` `3` stay counts here |
| `gh` | not seam's here: left to Vim and to your own keys (the window to the left). `<Esc>` goes back to the left side on every screen |
| `<Tab>` | with a review chosen, on a thread or a line that has one, folds or opens it, as `za`; anywhere else the next tab |
| `<Tab>` `o` `<S-Tab>` `D` | as in the tree |
| `gf` `gd` | in your own code: on a line of code, that line; on a file's line, the file; on a function's line, its declaration; on the head, the row's |
| `F` | the filter, as from the tree |
| `?` | every key here |
| `q` | close seam |

## The code

`J` on a function's, a type's or a file's row: its file's code on the left, whole, the cursor on the function or the type and its first line a few lines down the window, so the code around it is there to read and to move through (`design/mocks/code-in-file.png`); as wide as it needs up to 112 columns and 60% of the screen, the pane keeping 40% or more, a longer line cut with `…` at its edge; the pane on the right as beside the tree, but on the function, type or file the left is showing it has the Map in place of Code, what it is built from and used by, the diff on or off (a type with no Map has Types). The head is the trail, `Seams › createRun() › createQueue()`, with the range of changes after it when it is not from HEAD; the code's own head says what it is and where, and its display. Each line its number and the source as written, its colours from treesitter; a name from another file underlined where it lives, as in the tree; after a value's name with no type written, its type, dim, from the declared return of the call that made it (nothing when that is not written), and after a function's parameters its return the same way.

With the diff on (`D`), the code is drawn with the range's changes inline, as the pane's Code shows them, always whole: the new lines, and with `o` the old ones too.

The name under the cursor answers in the pane, or off a name the nearest on its line; a line with none, or a removed one, the function: a call its function (`called at line N`), a type its views, an imported value its file, a value, a parameter, a field or a method its Types view, headed with where it was made (`queue  made by createQueue, line 37  used 12 times`), what it is a parameter of, or the type it is in and its file. A field or method shows the type it is in with its lines lit, then each repo type it names written out under `is`, `takes` or `returns`. A value or parameter no type is written for: `no type is written for it; the TypeScript server says`, dim, then the type the server says, each repo type in it written out under `is`; `asking the TypeScript server` until it has answered, and `no type is written for it` alone without a server. A value's or a call's later uses in the code are lit, the name and its line. The status line says the name under the cursor and its type.

| Key | Does |
|---|---|
| `j` `k` and Vim's motions | move, through the whole file; the pane follows the name under the cursor, else the nearest on the line; on a line with none, the function the line sits in, outside every function the file (the type, on a type's own lines) |
| `]c` `[c` | the next or previous change in the range, its lines numbered in the signs' colours, or with the diff on where its lines are |
| `J` | on a call, a type or an imported name, the code screen on its function, type or file, on top of the trail |
| `J` `<CR>` | with a review chosen: on a thread, it read full-screen in the review, `<Esc>` or `K` there back to the code; `<CR>` on a line a thread is anchored on, that thread, and `J` too where the name under the cursor is none it goes to |
| `K` | back: the previous on the trail, the cursor on the very name you left from; a count goes back more (`3K`); from the first, the tree on its row, or the review as it was left when the code was opened from it |
| `gu` | walk the uses of the name under the cursor when it is a repo function, value or type, else of the function or type the code is: the code screen on each use in turn, the function it sits in (in a type or at a file's top, the file), the cursor on the name, its line lit and a third of the way down. A function's uses are its calls, one a call; a value's and a type's each place another file names it and, in its own file, each place a declaration names it; a type's, too, the functions that give or take it without naming it, when no other type has its name. By file then line, tests last, through the filter's used by. It starts on the use the cursor is on, else the first; on top of the trail, so `K` goes back to the very name, however many were seen, and `J` from a use comes back to it with `K`. The pane lists them all (Uses). Nothing uses it: said, nothing opened. In `?` |
| `gs` | the code, or its types: the function's line, then its values in the order made, `name  Type`, each function inside under its own line, indented; a file, its declarations. With the diff on, a line whose signature changed as it was, `-` on red, over itself, `+` on green, and a type opened with its own `+` `-` lines |
| `D` | the diff on or off, here and in the pane, as beside the tree; `o` the old lines with it. On, every line the range changed in the file is lit; in the pane a function's own lines then against its lines now, and where no declaration of that name changed (a file's own body, a test file's) the file's changes on the lines shown |
| `+` `-` | on a name in the code: more of its type, and less, as the TypeScript server tells it, in the pane's Types (The pane, More of a type); hinted `+ its type` on a name, `+ more` past the first level, `- less` once a level is opened. In its types, open or close the type under the cursor, as in the pane |
| `<Tab>` | the pane's next tab, for the name under the cursor, Uses too on a walk of uses |
| `<M-j>` `<M-k>` | scroll the pane half a screen, the cursor staying in the code |
| `/` | search the names, as in the tree: a function or a file goes on to its code screen, a type shows in the pane |
| `F` | the filter, as from the tree; closed, the code and the pane drawn again under it |
| `gp` | the pane hidden, the code across the whole screen (`design/mocks/code-pane-hidden.png`); again, the pane back. For as long as seam is open; in the pane itself too |
| `L` `H` | on a walk, its next or previous stop, a count more (`3L`), in place of what is on the trail from the walk's stop on; round the ends: past the last the first again, before the first the last, said as it goes round, `past the last use of save(), the first again`. The head says where: what the walk is of, the stop, which of how many. A walk of uses (`gu`): `uses of save()  ›  run()   2/5`, `K` from a use back to where `gu` was pressed. Opened from a review that is still active, the review's parts, each chunk in the order the review reads: `● review  ›  §2 section  ›  1. group  ›  chunk   3/17`, `K` back to the review on that chunk; a walk of uses started on one steps until `K` ends it. |
| `gf` `gd` | in your own code: the line under the cursor; on the head, what the code is |
| `gb` | with a review active, back to the review's screen as you left it, as from the tree |
| `c` | start a thread on the line under the cursor, in visual mode on the lines selected, the composer under them; with no review chosen the reviews float first, as in the pane |
| `r` `e` `d` `a` `t` | on a thread or a line that has one: reply, edit or delete your own message, accept or reopen it, pick its label, as in a review. Seam's whether a review is chosen or not, so Vim's `e` and `t` do not move the cursor here |
| `za` `<Tab>` | with a review chosen, on a thread or a line that has one: fold or open it; `<Tab>` anywhere else is the pane's, as above |
| `zM` `zR` | with a review chosen: every thread folded to its envelope, or open under its code, as in a review's pane |
| `]n` `[n` `zn` | with a review chosen: the next or previous line it says something of, what it says beside the code; its marks hidden or shown (Notes by the line numbers) |
| `]t` `[t` | the next or previous thread in the code, centred; at the last or the first, nothing |
| `gr` `1` `2` `3` `gh` | the reviews, and with one chosen the tabs, as anywhere, the cursor on the function or file the code is: `gh` and `1` its row in the tree, `2` the first chunk on its lines, else in its file, `3` the first thread in its file |
| `H` | off a walk, Vim's own |
| `?` | every key here |
| `q` | close seam |

The code's head gives the cursor back to the code. In the pane, the pane's keys; `<Esc>` and `K` as above.

## The filter

`F` opens it, on the tree, in the pane and on the code screen, and closes it (`design/mocks/filter-float.png`). It was the lens, on `gl`, which is now left to Vim and to your own keys. A float over the tree. Its first row is the range of changes, `changes  from HEAD  to the working tree`, ending at the files as they are unless an end is picked or a review's section is of some commits, what the signs, `gc`, `]c` `[c` and the diff follow; it is kept while seam is open. Then one row a rule: a folder or file picked, or a pattern typed. In each of contracts, built from and used by, a rule shows `only` what it holds, `hide`s it, or leaves the column be (`·`). It is kept in `.seams/lens.json` at the root of the repository. Each column it hides something from says how many on a line it already has, `+3 hidden  L filter`; nothing hidden gets a row.

| Key | Does |
|---|---|
| `j` `k` | the next or previous row |
| `c` `b` `u` | turn contracts, built from or used by on this row: only, hide, neither |
| `<Space>` | all three together: only, hide, neither; on `+ add`, the picker |
| `C` `B` `U` | clear contracts, built from or used by on every row |
| `X` | clear every row; the rows stay |
| `a` | the picker: folders, or type a pattern and it lists what it matches as you type; `<CR>` on the pattern takes all it matches, on a folder or file just that; `<Tab>` picks several. A new rule does nothing until a column is turned |
| `e` | edit this row's pattern; the panel lists what it matches as you type |
| `d` | delete this row |
| `f` `t` | where the range starts, where it ends, chosen from the list below; the other end stays |
| `x` | the range back to HEAD and the working tree |
| `q` `<Esc>` `F` | close |

A pattern is a file name (`*.test.*`), a folder anywhere (`tests/`), a path (`packages/*/scripts/**`, or `**checklist**` for that text anywhere in it), a regex on the path between slashes (`/\.(test|spec)\./`), or any other text found in the path. All but a regex ignore case unless they have a capital.

### Where the range starts and ends

`f` or `t` in the filter (`F`), one list for both ends, its title saying which is picked and what the other is. The first row is what is not committed yet, for the end the working tree. Then a row for each commit where other branches were left, with their names: branches left at one commit are one row, and those with no commit here since are in no row. A row's date is the last commit made in its branch, the first one named, and the rows and the names go by it, the last worked on first. Each row says how many commits were made here since it was left and how many files changed, and opens to those commits. On a commit, a range that starts there is that commit and those above it under the same row; those the range leaves out are dim. A branch is compared from where it was left, not from its last commit; for the end it is its last commit, checked out or not. Each row's counts are those of the range picking it would show. A branch picked for the end that does not come after the start is shown whole, from where it was left; a commit that does not, alone; a start that does not come before the end lets the end go, back to the working tree. Each is said.

| Key | Does |
|---|---|
| `j` `k` | the next or previous row, and Vim's own motions |
| `l` `h` | open the row to its commits; close it, from a commit too |
| `-` | close every row |
| `<CR>` | the range starts here, or ends here |
| `f` `t` | the start or the end picked instead |
| `V` `<CR>` | the commits selected, alone: the range ends at the newest of them, whatever came after and whatever is checked out |
| `/` | type one: every branch, tag and commit by name, or any ref git knows (`HEAD~3`, a hash), taken as it is |
| `q` `<Esc>` | back, nothing changed |

## A review

A JSON file under `.reviews/` at the root of the repository, written by an agent or started in seam: sections of groups, a group a claim about the change with its words and its members, the files it is about, and threads, each on a line, on a range of lines or general (SPEC.md, Reviews). A member is a file, shown as its whole diff, or in a review written the older way a chunk: some lines of a file with a label and notes on them. Its prose, its notes and its messages are shown as the file has them: seam writes none of them. One review is the active one for as long as seam is open, chosen with `gr`. Every screen then shows its notes and threads on the code, and the left column has two tabs more.

### Choosing one

`gr` opens a float over the screen shown (`design/mocks/review-float.png`). On its left the reviews, the open ones first and the newest first, the closed under a rule: each its title, its sections, its threads, how long ago its file changed and, at the right, the threads yours to answer, `󰇮 2`, and those waiting on the agent, `󱡯 5`; the active one is marked `◆`. On its right the review under the cursor: its file, the start of its first prose section, its sections with their files or chunks counted, its open threads. Choosing one changes no screen: the head names it, the range of changes starts at its `diff.from` and the diff is turned on.

| Key | Does |
|---|---|
| `j` `k` `<Down>` `<Up>` `<C-n>` `<C-p>` | the next or previous review |
| `<CR>` `J` `l` | make it the active review |
| `n` | a new one: asks its title, the branch's name offered (`Review notes` on `main` or `master`), writes `.reviews/<slug>.json` with no sections, for threads only, and makes it the active one |
| `s` | close the review under the cursor, or open it again: its `status` in the file |
| `x` | no active review, every screen as it is without one; from the review's own screen, the tree |
| `<M-j>` `<M-k>` | scroll the right side a line |
| `R` | read the files again, for the float: the active review on the screens is as it was read when chosen |
| `<Esc>` `q` `K` `h` `gr` | close the float, nothing changed |

### The tabs

`1` Tree, `2` Changes, `3` Threads, at the head of the left column, the one shown lit; after them the threads counted, `󰇮 2  󱡯 5`. Changes and Threads are the review's own screen: the head over it, `Seam › Reviews › title`, its sections and threads counted and the commit its diff starts from; a list on the left, 54 columns; a pane on the right with its own head.

The cursor stays on the same thing across them. From the tree or the code to Changes it lands on the first chunk on the lines of the function the cursor was on, else on the first member in its file, a file a group lists or a chunk, else under its folder; to Threads, on the first thread in its file. From Changes or Threads to the tree, on the function the chunk or the thread's line sits in, else its file, and from a file's row on the file; from the pane, on what the line under the cursor is, or the code a reference there names. In Changes a row already as good a match keeps the cursor, a group's row or a goal's standing for its first member, and with nothing to match either list is as it was left. Between Changes and Threads each is shown on the row it was left on.

| Key | Does |
|---|---|
| `1` `2` `3` | that tab, from the list and from the pane; `2` from a section's list, a thread or prose read full-screen is Changes again |
| `gh` | on the list and in a thread: the tree, as `1`. In the pane it is not seam's, left to your own keys |
| `L` `H` | on the Changes list, and in its pane: the next or previous row of the kind the cursor is on, whatever section it is in: from a section's title the next section's, from a group's title the next group's, from a file or a step the next one, over the titles between (`}` `{` stop at every title); on the Threads list the next or previous thread by its number, `#1` `#2` `#3`, wherever the list has it; round the ends. The tabs are `1` `2` `3` |
| `gb` | back to where the last jump left from, the pane scrolled as it was: `3`, `g`, a thread opened full-screen from Changes. With none, said |
| `gr` | the reviews |
| `gf` `gd` | that place in your own code, as anywhere |
| `?` | every key where the cursor is |
| `q` | close seam |

### Changes

The list is the review in its own order, grouped as the review groups it (`design/mocks/review-changes.png`). A prose section is one row, `¶` and its title. A section with members is a goal, numbered: its title, and under it its files counted, the folder they are all under, `7 files in src/routes/`, what they added and removed, `+124 -3`, and its open threads, `󰇮 1` yours to answer, else `󱡯 1` waiting on the agent. Then each of its groups, a row of nothing over it: the group's title in full, wrapped, as a heading, and under it its members. A file is its name, its folder dim after it, from the goal's folder on, as much of it as fits, its `+` `-` as the tree counts them and its open threads; a file the range deleted is struck through. A chunk is its label, the function in it coloured as the tree colours it, its file dim after it, its own `+` `-` and its open threads. A group of prose alone is `¶` and its title. Changed files no group names have no row: the grouping need not cover the change.

A section that tells how something happens (`design/mocks/story-overview.png`) has its shapes first, under `Data`, each its name and the moments it goes through, `idle → running → failed`; then its steps in the order they run, numbered through the section, where they run said dim over them, and under a step what it leaves each shape in, `chat.reply → running`. Files the group lists come after its steps, under `the files`. The pane on the section is its words, the shapes and the steps; on a shape, each moment filled in, what changed from the one before lit, the step that brings it about, and its type in the code (`story-data.png`); on a step, what it does, the shapes it changes filled in, then its whole function with what is said of a line in the margin beside it (`story-step.png`). `↖` points at the line above.

The pane shows the row (`design/mocks/review-group.png`): a prose section, its prose; a goal, every member under its groups' titles; a group, its words first, shown without a key, then each member's diff; a group of prose, its words; a member, that file or chunk alone, the words of its group hidden until `s`.

| Key | Does |
|---|---|
| `j` `k` `<Down>` `<Up>` | the next or previous section, group or member; the pane follows |
| `l` | into the pane, the cursor on its first chunk; on a group's row on its first row, the group's words |
| `<CR>` | on a member's row, as `J`; on any other, as `l` |
| `J` | on a member's row: the code screen, a stop of the review's walk (On the code screen), `K` there back to this row. A chunk opens on the function it is in, else its file; a file on the file, at the first line the range changed; a deleted file has no code to open, which is said, as of a path not found, a folder or a binary file, each named so after its path in the pane. On a group's row, the same on its first member that has code to open; on a group of prose, it read full-screen, `K` `<Esc>` back. On a goal's row, its own list (A section). On a shape's row, the code screen on its type; on the row of a section with data or steps, into the pane. In the pane, on a shape or a step named there, the list on it, `gb` back. On a prose section's row, it read full-screen, the pane alone: `L` `H` the next or previous section, `K` `<Esc>` back |
| `za` | fold the goal the row is in to one line, `▸ 4 groups · 7 files`, or open it |
| `}` `{` | the next or previous group or section |
| `]t` `[t` | the next or previous row that shows an open thread: a goal's, a member's |
| `<Tab>` | on a member's row, the pane's next view of it: Explain, the file or chunk with its threads and its notes marked, then Types and Map of the function a chunk is in or of the file, those it has, round. On a step whose lines changed, Diff after Explain |
| `s` | on a group's row, its words hidden, or shown again; on a member's row, the words of its group shown over it, or hidden again; on a section's head, the section's words and each of its groups' |
| `D` | on a file, its changed lines with the unchanged runs folded, or every line of it; on a chunk, its own lines or its file's diff; on a step, its function or its whole file, the line under the cursor staying there |
| `<S-Tab>` `zM` `zR` `zn` `o` | as in the pane, from the list |
| `<M-j>` `<M-k>` | scroll the pane half a screen, the cursor staying in the list |
| `c` | into the pane on its first chunk, saying to put the cursor on a line and press `c` |
| `n` | a new general thread, in Threads |

### A section

`J` on a goal's row: the section alone, its bar `Groups & Chunks`. Its title, `§`, then each group, `▸ 1.` and its title, with its members under it: a chunk its label, its `+` `-` and its open threads, its file and lines under; a file its name, its folder under; a group of prose alone is `¶`. The pane shows the row as Changes does: on `§` the whole section, on a group its words and its members, on a member that file or chunk alone. The head over the screen says which section of how many. It is the list Changes has for the goal, alone on the screen.

| Key | Does |
|---|---|
| `j` `k` | the next or previous group or chunk |
| `}` `{` | the next or previous group |
| `l` | into the pane |
| `J` `<CR>` | on a member, the code screen on it, `K` there back to this row; on a group, on its first member that has code to open; on a group of prose, it read full-screen, `K` `<Esc>` back |
| `K` | back to Changes, on the row of the same group or member |
| `L` `H` | the next or previous section, round the ends |
| `<Tab>` | on a member, the pane's next view, as in Changes |

### The pane

A chunk is its head, `▾`, the file and lines, its label and `+` `-`; with `s`, the prose of its group and its own summary, a bar down their left; then its lines of the diff from the review's base, a few lines around them, new lines on green and how many each replaced, or those too, on red (`o`). A file a group lists is drawn the same way with no lines after its name: the file's whole diff, each run of unchanged lines folded to `⋯ 12 lines unchanged`, and `deleted` after the name of one the range removed, its old lines all red. A group's words are markdown, a fenced block in them drawn as written; a ```` ```mermaid ```` fence, a flowchart or a `stateDiagram-v2`, is drawn as a diagram by dia.nvim when it is installed, as wide as the pane leaves it (top to bottom where left to right does not fit), and as written without dia, when dia cannot read it, or when no way fits. Each note marked right of its line's number, shown beside as the cursor rests (Notes by the line numbers). A thread is its envelope left of the line's number, on the first line it is about, and nothing else: the code reads as code. `za` on a line it is about opens it under its last line, a bracket down its lines, and folds it back; `]t` `[t` go from one to the next, open or not; a thread just written folds to its envelope too. Several on a line are one envelope, the move that asks most of you, and open together. Open, a thread is its mark, `󰇮` yours to answer, `󱡯` waiting on the agent, `󰗡` accepted (thread.nvim's shapes for the same moves; `●` `◐` `✓` with `vim.g.have_nerd_font = false`), its number, label and title; then the lead of its first message, its text above its first `##` heading (all of it when it has none); one dim line counting what more the thread has, each `##` section of that message by its heading, one that holds a Mermaid fence as `diagram`, then its places to look and its replies, `example · diagram · fix · 2 places · 1 reply`; and its last reply, cut to its lead too. `J` reads it whole (`design/mocks/thread-layout-3.png`). A `backticked` name seam knows is underlined (A reference in prose). The pane's head names what is shown and, in its third line, what is on: the view, how the threads are folded, `notes hidden (zn)` while they are, `chunk only` or `whole file` on a chunk, `changed lines` or `every line` on a file.

| Key | Does |
|---|---|
| `<Esc>` `K` | back to the list |
| `}` `{` | the next or previous chunk, group or block of prose, centred |
| `]t` `[t` | the next or previous thread, centred |
| `]r` `[r` | the next or previous reference, round the ends |
| `J` `<CR>` | on a folded chunk, open it; on a thread, it read full-screen, or with the cursor on a reference in it, that reference followed; on prose, the reference on the line followed, the nearest; on a line of code or a chunk's head, the code screen on that line, `K` there back here |
| `za` `<Tab>` | fold or open what is under the cursor: a chunk, on its head, to one line, `▸`; a thread, on it or on its line, to its envelope. `<Tab>` where there is nothing to fold, the next view of a chunk shown alone |
| `<S-Tab>` | every chunk of the section folded, or all open when any is folded |
| `o` | the old lines with the new ones, or how many each replaced, as beside the tree. A review's code is always its diff |
| `zM` `zR` | every thread its envelope alone, as a review opens; every thread open and the section's chunks open |
| `s` | the words over the group the cursor is in, shown or hidden again: the group's prose and each chunk's summary over its code (`design/mocks/review-quiet.png`, `review-quiet-told.png`). Hidden at first: a chunk or a file is its code with its notes marked, its head and its group's title saying `explained (s)` while there is more. On a group's own row of the list it is the other way: its words are what the row shows, first, and `s` hides them or shows them again. A thread's words are shown, being asked for |
| `]n` `[n` | the next or previous note, its lines', beside them (Notes by the line numbers) |
| `zn` | the notes' marks hidden, the code alone, or shown again; a chunk's head then counts them, `2 notes (zn)` |
| `D` | a chunk's own lines, or the whole file's diff; a file's changed lines, or every line of it |
| `g` | on a thread, Threads on it; `gb` comes back |
| `c` `r` `e` `d` `a` `t` `n` | threads (Writing threads) |

### Threads

The list is the review's threads by whose move it is (`design/mocks/review-threads.png`): `Your turn`, those the agent spoke last on; `Waiting on agent`, those you did; `Accepted`. Each its mark and title, then its label, its file and line or `general`, its messages and chunks counted. The pane shows the thread under the cursor: the lines it is anchored on, with the diff, unless a message brings them; then each message, its author and its text, a Mermaid fence in it a diagram, and the chunks it brings as its places to look, a line each (`design/mocks/thread-layout-1.png`).

| Key | Does |
|---|---|
| `j` `k` | the next or previous thread; the pane follows |
| `l` `<CR>` | into the pane |
| `J` | the thread full-screen, the pane alone |
| `gp` | the thread full-screen with seam's own pane beside it (below); every thread opened after has it, until `gp` there takes it away |
| `n` `c` | a new general thread, anchored on nothing: the composer at the top of the pane |
| `r` | reply to the thread under the cursor |
| `a` | accept it, or open it again. Accepted, it joins `Accepted` and the cursor moves on to the top of the pile: the first open thread the list has, those yours to answer before those waiting on the agent |
| `t` | pick its label |
| `g` | its lines in Changes: the list on the row of the first chunk that holds them, or of the file when a group lists it, the cursor in the pane on the thread; `gb` comes back, Changes then on the row it was left on. A thread on lines no section has, the code screen on them; a general one says so |
| `f` | the filter: all, your turn, waiting, open, accepted, round; named over the list when it is not all |
| `]t` `[t` | the next or previous open thread |
| `<S-Tab>` | the thread's chunks all folded, or all open when any is folded: its places to look are folded at first |
| `zM` | the thread's chunks all folded |
| `zR` | the thread's chunks all open |
| `H` | Changes |

A message's chunks are its places to look, under `Places to look` at the message's end: each one line, folded, whether the message is answered or not, its number, its label in full, wrapped where it is long, then its file and lines dim, `▸ 1  signInSearchOf keeps a redirect that isAppAddress let through  signIn.ts:25-39`. `}` `{` step through them. `za` on one opens it there as a step of a tour (`design/mocks/thread-tour.png`): numbered `1/3`, its file and lines, its label, the words written for it (its `summary`) under its head, then its lines, its notes marked by their numbers. `J` on one is the code screen on its lines, `K` there back to the line. While the cursor is on one, what its notes say is shown under their lines, in rows that are no line of the code, wherever its file is drawn: in seam's pane beside the thread (`gp`, below) and on the code screen `J` opens (`design/mocks/thread-layout-2.png`). The words are the review's own, as everywhere: a thread with one chunk, or none but its anchor, was written that way.

`gp` puts seam's own pane beside a thread read full-screen (`design/mocks/thread-pane.png`), off until asked for and then kept for every thread while seam is open. It is the pane the code screen has, with its tabs and keys: on the name under the cursor in the thread's code, else the nearest on the line; on a reference in the prose, the code it names; on a line of code with no name, the function the line sits in; on a place to look, the function that holds all of that chunk's lines, else their file, scrolled to its first line, its notes shown under their lines; anywhere else the function the thread is anchored in, its file where it sits in none, scrolled to the thread's line, the thread itself there as one line. A general thread with the cursor on no code leaves it empty. `<C-w>l` goes into it, `<Esc>` back to the thread.

A thread full-screen, and the pane beside the list:

| Key | Does |
|---|---|
| `K` `<Esc>` | full-screen, back to where it was opened from: the list, the line in Changes, the code screen, the tree's pane. In the pane beside the list, the list |
| `L` `H` | full-screen, the next or previous thread by its number, `#1` `#2` `#3`, of those the list's filter keeps, round the ends |
| `}` `{` | the next or previous place to look: its line, or its head when it is open |
| `gp` | full-screen, seam's pane beside the thread, or gone again; in the pane itself too. Beside the list, the thread full-screen with it |
| `<M-j>` `<M-k>` | scroll seam's pane beside the thread half a screen, the cursor staying in the thread; with no pane beside it, the thread itself |
| `g` | its lines in Changes; `gb` comes back |
| `J` `<CR>` | on a place to look, the code screen on its lines, its notes under them, `K` `gb` there back to the line (a reference under the cursor in its label is followed instead); on a message, the reference on the line followed; else the code screen on the thread's lines, or on the line of code under the cursor |
| `r` `a` `t` | reply to it, accept or reopen it, pick its label, wherever the cursor is. Accepted, the pane moves on to the top of the pile, as the list does, shown from its first line |
| `e` `d` | your own message under the cursor, else your last in the thread |
| `c` | on a line of code a message brings, a new thread on that line; anywhere else a new general thread |
| `za` `<Tab>` | fold or open the chunk the cursor is in: a place to look opened is its code there, folded its one line again |
| `<S-Tab>` `zM` `zR` | the thread's chunks, as from the list |

### Writing threads

In the review's pane, in the pane beside the tree and on the code screen, wherever the code is shown. A thread is saved to the review's file as it is sent, and an agent answers in the file. Seam reads the file again when it has changed: before each thing it saves, when Neovim gets the focus back, when the cursor has been still a while, and when the review is chosen again. So what an agent wrote meanwhile is shown, and a save here goes on top of it.

| Key | Does |
|---|---|
| `c` | a new thread on the line of code under the cursor; on a chunk's head or its prose, on the chunk's first line. The composer opens under the line |
| `c` in visual mode | a new thread on the lines of code selected, of one file |
| `r` | reply to the thread under the cursor, or the open one on this line; none there, said |
| `e` | edit your own message under the cursor, else your last in the thread, in place. The agent's cannot be |
| `d` | delete it, its text kept in register `"`; the thread goes with its only message. From the thread's heading, your last message only when it is drawn there; else it says so |
| `a` | accept the thread, or open it again |
| `t` | its label, in a float: `b` bug, `f` flaw, `d` decision, `q` question, `e` explanation, `s` suggestion, `n` note, or `j` `k` and `<CR>`; `<Esc>` leaves it as it was. Wherever a thread is named its label is a shape and the word, in the label's colour: thread.nvim's shapes for the same kinds, a note its comment's, from a Nerd Font, or plain ones (`ж` `≠` `⚖` `?` `¶` `✦` `❝`) with `vim.g.have_nerd_font = false` |
| `n` | on the review's screen, a new general thread: Threads, the composer at the top of its pane |

A thread follows its code: its file edited above it, it is drawn on the line its code is on now. Its code gone, or written in several places with nothing to say which, it stays on the line it had and its heading says `the code it was on has changed`.

The composer is a window under the line, in insert mode, its text markdown, growing to twelve lines as you type; over it the label, `you` and the place, under it its keys.

| Key | Does |
|---|---|
| `<C-s>` | send it, from insert or normal mode; an empty one sends nothing |
| `<CR>` | in normal mode, send it |
| `<C-l>` | on a new thread, its next label: `note` at first on a line, `question` on a general one |
| `q` | in normal mode, drop it, its text kept in register `"` |
| `<Esc>` | in normal mode, drop it: an empty one at once, else it asks and a second `<Esc>` drops it |

Leaving the composer's window sends what is written.

### Notes by the line numbers

What a review says of lines of code is marked right of their numbers, the code's text left as written, wherever the code is drawn with a review chosen: the code screen, the pane's Code beside the tree and on the code screen, the review's pane, a thread's chunks (`design/mocks/review-marks.png`). `•` a note on one line; `╭ │ ╰` down the lines of a note on several, its `lines`; `¶` on a function's first line, the prose of the group and the summary of each chunk about it, the function found from the index by the chunk's lines. A file a group lists has no lines of its own and so no `¶`: its group's words are on the group's row of Changes. On the review's pane a group's prose is over its chunks instead (`s`), and only the notes are marked, whether `s` shows the words or not. A thread keeps its own marks, left of the numbers. Marked or not, the code is never broken up: nothing the review says is a row of its own among the code's. The one place a note is shown without the cursor resting on it is a thread's place to look while the cursor is on its line (Threads): its notes are then drawn under their lines, in rows the cursor does not stop on, and not beside them too.

The cursor resting a moment on a marked line, anywhere in a note's lines, or in a function's head, its doc comment to the line its body opens, shows what is said there beside the code, in a window of its own, a note's lines lit while it shows (`review-note-pane.png`, `review-note-range.png`, `review-note-prose.png`). Where a pane is right of the code, the code screen's or seam's pane beside a thread read full-screen, it lies over the pane, level with the line, the pane's tab and rows left as they were (`review-note-thread.png`). Else, with the pane hidden (`gp`) and on the review's pane and the pane beside the tree, at the right edge of the code's own window, level with the line and clear of the text on every row it lies across (`review-note-nopane.png`, `review-note-changes.png`); under the lines it is about, or over them, when their text leaves no room beside. It never covers its own lines and never moves the code. Moving off puts it away; moving inside a note's lines keeps it; a key held through marked lines shows nothing on the way.

| Key | Does |
|---|---|
| `]n` `[n` | the next or previous marked place, centred, what is said there shown at once; nothing past the last or the first. `]n [n note` in the status line where there are some |
| `zn` | the marks hidden, the code alone, or shown again. With them hidden, `zn notes` in the status line where the review says something of the code, `notes hidden (zn)` in the pane's head and `2 notes (zn)` on a chunk's |

### A reference in prose

In a review's prose, notes and messages a `backticked` name is underlined when it names something of the repo: a file by its path, the end of its path or its name, with a line after it or not (`useShelf.ts:21`); a function, a value, a component or a type by its name (`useShelf()`, `<ScreenLoading>`, `Shelf`). The status line names the one `J` would follow.

| Key | Does |
|---|---|
| `J` `<CR>` | follow it: the code screen on the function, the type or the file's line, `K` there back to the review as it was. A name several places have opens a float of them at the cursor, those in the review's own files first: `1` to `9` or `<CR>` opens one, `<Esc>` `q` close it |
| `]r` `[r` | in the review's pane, the cursor on the next or previous reference, round the ends |

Beside the code a note's references are underlined but not followed: its window takes no cursor.

### On the code screen

`J` on a member puts the code screen on it as one stop of a walk, the review's members in the order the review reads: section by section, each group's files or chunks in turn. A file is a stop on the file itself, at the first line the range changed; a file the range deleted is no stop. The head says where, `● review  ›  §2 section  ›  1. group  ›  chunk   3/17`. Opened from a thread or a reference in a file no group has, it says how many parts there are, `17 parts   L first`.

| Key | Does |
|---|---|
| `L` `H` | the next or previous member, round the ends, said as it goes round. A count goes that many, one starting with `4` to `9`: `1` `2` `3` are the tabs here |
| `K` `<BS>` | back to the review, its list on the member the code is on; opened from the pane, the cursor back in the pane where it was |
| `gb` | the review's screen as it was left |
| `gu` | a walk of uses over it, `L` `H` stepping the uses until `K` ends it and the review's stops are back |
