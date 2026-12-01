-- Package types on demand: the package a declaration's file is in, the
-- declaration a definition lands in, a hover's code and the type it says,
-- a type's hover flat,
-- on source written here; then, when the trial copy of excalidraw with its
-- node_modules and a TypeScript server are here, a few names and values
-- looked up for real.
--   nvim -l tests/lookup.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local code = require 'seam.code'
local lookup = require 'seam.lookup'
local st = require 'seam.state'

local failures, checks = {}, 0
local function eq(got, want, what)
  checks = checks + 1
  if not vim.deep_equal(got, want) then
    failures[#failures + 1] = what .. ': want ' .. vim.inspect(want):gsub('%s+', ' ') .. '  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')'
    io.stdout:write('FAIL ' .. failures[#failures] .. '\n')
  end
end

-- the package from a path
eq(lookup.package '/r/node_modules/roughjs/bin/canvas.d.ts', 'roughjs', 'a package')
eq(lookup.package '/r/node_modules/@types/react/index.d.ts', '@types/react', 'a scoped package, its scope kept')
eq(lookup.package '/r/node_modules/a/node_modules/@firebase/storage/dist/storage.d.ts', '@firebase/storage', 'the package after the last node_modules')
eq(lookup.package '/r/node_modules/typescript/lib/lib.dom.d.ts', 'TypeScript’s lib.dom.d.ts', 'a TypeScript lib file')
eq(lookup.package '/m/tsgo/node_modules/@typescript/native-preview-linux-x64/lib/lib.es5.d.ts', 'TypeScript’s lib.es5.d.ts', 'tsgo’s lib file')
eq(lookup.package '/r/node_modules/foo/lib/lib.d.ts', 'foo', 'a lib.d.ts of another package is its package')
eq(lookup.package '/r/src/types.ts', nil, 'a file in no package')

-- the declaration a position is in
local SRC = [[
import type { Point } from "./geometry";
export declare class RoughCanvas {
    private gen;
    draw(drawable: Drawable): void;
}
declare namespace React {
    type ReactNode =
        | string
        | number;
    interface Props {
        children?: ReactNode;
    }
}
export interface Options {
  roughness?: number;
}
declare var HTMLCanvasElement: {
  new (): HTMLCanvasElement;
};
export declare function line(x: number): Point;
]]
local tree = vim.treesitter.get_string_parser(SRC, 'typescript'):parse()[1]:root()
local function decl(row, col)
  local s, e = lookup.decl(tree, row, col)
  return { s, e }
end
-- a declaration's own name, where the server's location starts at the line
local function named(row, col)
  local _, _, nm = lookup.decl(tree, row, col)
  return nm and vim.treesitter.get_node_text(nm, SRC)
end
eq(decl(1, 21), { 1, 4 }, 'a class, from its name, with its export and declare')
eq(decl(3, 6), { 1, 4 }, 'from inside it, the class')
eq(decl(6, 9), { 6, 8 }, 'a type alias in a namespace, not the namespace')
eq(decl(9, 14), { 9, 11 }, 'an interface in a namespace')
eq(decl(13, 17), { 13, 15 }, 'an exported interface')
eq(decl(16, 12), {}, 'a variable is no declaration of a type')
eq(decl(19, 24), { 19, 19 }, 'a function signature')
eq(decl(0, 15), {}, 'an import is none')
eq(named(6, 4), 'ReactNode', 'a type alias named from the start of its line')
eq(named(13, 0), 'Options', 'an exported interface named from the start of its line')

-- a hover's code, and the type it says
local function fence(x)
  return { kind = 'markdown', value = '```typescript\n' .. x .. '\n```\n' }
end
eq(lookup.hover_code(fence 'const root: Root'), 'const root: Root', 'the code in the fence')
eq(
  lookup.hover_code {
    kind = 'markdown',
    value = '```typescript\n(alias) function createRoot(container: Container): Root\nimport createRoot\n```\ncreateRoot lets you create a root.',
  },
  'function createRoot(container: Container): Root',
  'an alias: what kind of name, its import and the docs after left out'
)
eq(lookup.hover_code(fence 'function f(x: string): void (+2 overloads)'), 'function f(x: string): void', 'the overloads’ count left out')
eq(lookup.hover_code { { language = 'typescript', value = 'let a: number' } }, 'let a: number', 'a list of marked strings, the first')
eq(lookup.hover_code { kind = 'markdown', value = '' }, nil, 'nothing said')
eq({ lookup.hover_type 'const root: Root' }, { 'Root', false }, 'a const’s type')
eq({ lookup.hover_type 'let n: number | undefined' }, { 'number | undefined', false }, 'a let’s')
eq({ lookup.hover_type 'code?: string' }, { 'string', false }, 'a property’s, optional')
eq({ lookup.hover_type 'Props.code: string' }, { 'string', false }, 'a property with its type')
eq(
  { lookup.hover_type 'const ref: React.RefObject<{\n    promise: P | null;\n}>' },
  { 'React.RefObject<{ promise: P | null; }>', false },
  'a type over lines on one'
)
eq(
  { lookup.hover_type 'function createRoot(container: Container, options?: RootOptions): Root' },
  { 'createRoot(container: Container, options?: RootOptions): Root', true },
  'a function’s signature'
)
eq({ lookup.hover_type 'Root.render(children: React.ReactNode): void' }, { 'Root.render(children: React.ReactNode): void', true }, 'a method’s')
eq({ lookup.hover_type 'const f: () => void' }, { '() => void', false }, 'a value of a function type is a value')

-- the function a value is made by
local MADE = [[
const a = atom(false);
const b = await api.load(1)!;
const c = 1;
const [d] = useState();
]]
local mtree = vim.treesitter.get_string_parser(MADE, 'typescript'):parse()[1]:root()
eq(lookup.maker(mtree, 0, 6), { line = 1, col = 10 }, 'a call')
eq(lookup.maker(mtree, 1, 6), { line = 2, col = 20 }, 'a method’s name, through await and !')
eq(lookup.maker(mtree, 2, 6), nil, 'no call')
eq(lookup.maker(mtree, 3, 7), nil, 'a name destructured')

-- a type flat, as the server says `type __seam_shape = …`
eq(
  lookup.shaped(
    'Offsets',
    'type __seam_shape = {\n    top?: number | undefined;\n    a: string | undefined;\n    onDock?: ((docked: boolean) => void) | undefined;\n}'
  ),
  { 'type Offsets = {', '    top?: number;', '    a: string | undefined;', '    onDock?: (docked: boolean) => void;', '}' },
  'named its own, | undefined left out after a ?: alone, a function out of its parentheses'
)
eq(
  lookup.shaped(
    'V',
    'type __seam_shape = {\n    ui?: true | {\n        reserve?: {\n            a?: boolean | undefined;\n        } | undefined;\n        b: {\n            c: 1;\n        } | undefined;\n    } | undefined;\n}'
  ),
  {
    'type V = {',
    '    ui?: true | {',
    '        reserve?: {',
    '            a?: boolean;',
    '        };',
    '        b: {',
    '            c: 1;',
    '        } | undefined;',
    '    };',
    '}',
  },
  'an object a ?: opens, closed without | undefined; one a plain field opens, kept'
)
eq(lookup.shaped('F', 'type __seam_shape = {}'), nil, 'no object: a function’s type, flat')
eq(lookup.shaped('F', 'type F = {}'), nil, 'not the alias asked')
eq(lookup.shaped('F', nil), nil, 'no hover')

-- for real: the trial copy of excalidraw, its node_modules, a server
local REPO = '/tmp/seam-npm-trial/excalidraw'
local cmd = vim.uv.fs_stat(REPO .. '/node_modules/roughjs') and require('seam.tsserver').command(REPO)
if not cmd then
  io.stdout:write 'no trial repo with node_modules, or no TypeScript server: nothing looked up for real\n'
else
  st.root, code.root = REPO, REPO
  local CASES = {
    { 'RoughCanvas', 'packages/excalidraw/scene/types.ts', nil, 'roughjs', 'export declare class RoughCanvas' },
    { 'ReactNode', 'packages/excalidraw/components/DialogActionButton.tsx', nil, '@types/react', 'type ReactNode =' },
    { 'HTMLCanvasElement', 'packages/excalidraw/scene/types.ts', nil, 'TypeScript’s lib.dom.d.ts', 'interface HTMLCanvasElement' },
  }
  for _, c in ipairs(CASES) do
    local landed = false
    local t = vim.uv.hrtime()
    eq(
      lookup.get(c[1], c[2], c[3], function()
        landed = true
      end),
      nil,
      c[1] .. ': nothing the first time, the server asked'
    )
    vim.wait(30000, function()
      return landed
    end, 5)
    local got = lookup.get(c[1], c[2], c[3], function() end)
    local first = got and vim.trim(code.file(got.key).lines[got.s] or '') or ''
    eq({ landed, got and got.pkg, first:sub(1, #c[5]) }, { true, c[4], c[5] }, c[1] .. ' looked up')
    io.stdout:write(('%s in %.0f ms\n'):format(c[1], (vim.uv.hrtime() - t) / 1e6))
  end
  -- a value no type is written for, asked where it is made
  local VALUES = {
    { 'excalidraw-app/index.tsx', 11, 6, 'Root', 'Root', '@types/react-dom' },
    -- an intersection, A where the function that made it writes it
    { 'excalidraw-app/collab/Collab.tsx', 101, 13, 'PrimitiveAtom<boolean>', 'PrimitiveAtom', 'jotai' },
    { 'excalidraw-app/index.tsx', 2, 9, 'createRoot(', nil, nil, '@types/react-dom' },
  }
  for _, c in ipairs(VALUES) do
    local at, landed = { line = c[2], col = c[3] }, false
    local t = vim.uv.hrtime()
    local got, asking = lookup.value(c[1], at, function()
      landed = true
    end)
    eq({ got, asking }, { nil, true }, c[1] .. ':' .. c[2] .. ': nothing the first time, the server asked')
    vim.wait(30000, function()
      return landed
    end, 5)
    got = lookup.value(c[1], at, function() end) or {}
    local first = got.def and vim.trim(code.file(got.def.key).lines[got.def.s] or '') or ''
    eq(
      { (got.type or ''):find(c[4], 1, true) ~= nil, got.def and got.def.name, got.def and got.def.pkg, got.fn and got.pkg or nil },
      { true, c[5], c[6], c[7] },
      c[1] .. ':' .. c[2] .. ' asked: ' .. tostring(got.type) .. ' ' .. first
    )
    io.stdout:write(('%s:%d in %.0f ms: %s\n'):format(c[1], c[2], (vim.uv.hrtime() - t) / 1e6, tostring(got.code)))
  end
  -- a repo type flat, and in full
  local SHAPES = {
    { 'ViewportOffsets', 'packages/excalidraw/types.ts', '    ui?: true | ViewportOffsetsOptions;', '        reserve?: {' },
    { 'UnsubscribeCallback', 'packages/excalidraw/types.ts' },
  }
  for _, c in ipairs(SHAPES) do
    local landed, t = false, vim.uv.hrtime()
    local got, asking = lookup.shape(c[1], c[2], function()
      landed = true
    end)
    eq({ got, asking }, { nil, true }, c[1] .. ': nothing the first time, the server asked')
    vim.wait(30000, function()
      return landed
    end, 5)
    got = lookup.shape(c[1], c[2], function() end)
    if c[3] then
      eq({ got and vim.tbl_contains(got.flat, c[3]), got and vim.tbl_contains(got.full, c[4]) }, { true, true }, c[1] .. ' flat and in full')
    else
      eq(got, false, c[1] .. ': a function’s type, no object')
    end
    io.stdout:write(('%s flat in %.0f ms\n'):format(c[1], (vim.uv.hrtime() - t) / 1e6))
  end
  -- at the position given: the import specifier of DialogActionButton.tsx
  local landed = false
  lookup.get('ReactNode', 'packages/excalidraw/components/DialogActionButton.tsx', { line = 7, col = 14 }, function()
    landed = true
  end)
  eq(landed, false, 'cached per name and file: no second ask')
  lookup.stop()
  vim.wait(3000, function()
    return #vim.lsp.get_clients { name = 'seam-lookup' } == 0
  end, 10)
  eq(vim.lsp.get_clients { name = 'seam-lookup' }, {}, 'stopped, no client left')
end

-- more or less of a name's type on the code screen (seam.told): + a level
-- further in while the server says there is more, - a level back
do
  local told = require 'seam.told'
  local pane = require 'seam.pane'
  local was = { st.screen, st.code, st.view, st.root, lookup.told, lookup.available, pane.redraw, st.pane_off }
  local asked, drawn = {}, 0
  -- a server with two levels to tell of the name at 3:4
  lookup.available = function()
    return true
  end
  lookup.told = function(path, at, level, done)
    asked[#asked + 1] = ('%s:%d:%d@%d%s'):format(path, at.line, at.col, level, done and '!' or '')
    local key, lines = 'told-spec:' .. level, { 'let x: L' .. level }
    require('seam.code').virtual(key, 'hover.ts', lines)
    return { key = key, lines = lines, pre = 4, more = level < 2 }
  end
  pane.redraw = function()
    drawn = drawn + 1
  end
  local x = { kind = 'name', key = 'name:a.ts:3:4:x' }
  st.root, st.screen, st.pane_off = '/told', 'code', nil
  st.view = { display = {}, at = 'Code' }
  st.code = { display = 'code', trail = { { kind = 'file', path = 'a.ts' } }, n = { kind = 'value', name = 'x', line = 7, col = 2 }, subject = x }
  eq({ told.keys() }, { true, false }, 'on a name with no level opened, + alone acts')
  eq(told.level(x), 0, 'none opened')
  eq(#told.rows(x), 0, 'and the pane leads with nothing')
  told.step(-1)
  eq({ told.level(x), drawn }, { 0, 0 }, '- with none opened does nothing')
  told.step(1)
  eq({ told.level(x), st.view.at, drawn }, { 1, 'Types', 1 }, '+ opens a level, the pane on its Types')
  eq({ told.keys() }, { true, true }, 'then both act')
  local rows = told.rows(x)
  eq(rows[1]:text(), ' the TypeScript server says, 1 level in', 'the pane leads with what the server said, and how far in')
  eq(#rows, 3, 'its code, and an empty row')
  eq(asked[#asked], 'a.ts:7:2@1!', 'asked where the name is written, at that level')
  told.step(1)
  eq(told.level(x), 2, '+ again, a level further in')
  eq(told.rows(x)[1]:text(), ' the TypeScript server says, 2 levels in, all of it', 'the last level says it is')
  eq({ told.keys() }, { false, true }, 'and + no longer acts')
  told.step(1)
  eq(told.level(x), 2, 'nor does it go further')
  -- the name's other places share its level, asked where it was first
  st.code.n = { kind = 'value', name = 'x', line = 12, col = 9 }
  told.rows(x)
  eq(asked[#asked], 'a.ts:7:2@2!', 'another use of the name is told at its level, from the place first asked')
  told.step(-1)
  told.step(-1)
  eq({ told.level(x), st.view.at }, { 0, 'Code' }, '- back to none, the pane on the tab it was on')
  st.code.display = 'types'
  eq({ told.keys() }, { false, false }, 'in the code’s types, + and - are the types’ own')
  st.code.display, st.screen = 'code', 'tree'
  eq({ told.keys() }, { false, false }, 'and beside the tree neither acts')
  st.screen, st.code, st.view, st.root, lookup.told, lookup.available, pane.redraw, st.pane_off = was[1], was[2], was[3], was[4], was[5], was[6], was[7], was[8]
end

io.stdout:write(('lookup: %d checks, %d failures\n'):format(checks, #failures))
vim.cmd(#failures == 0 and 'qa!' or 'cquit 1')
