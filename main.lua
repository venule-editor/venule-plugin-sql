-- What the commands of venule-sql do. Each function in `sql` belongs to an entry in plugin.toml.
local sql = {}

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function add(list, x) list[#list + 1] = x end
local function lines(s) return ((s or ""):gsub("\r\n", "\n") .. "\n"):gmatch("(.-)\n") end
local function set(s) local t = {} for w in s:gmatch("%S+") do t[w] = true end return t end

-- Databases ----------------------------------------------------------------------
-- A database is { kind = "postgres" | "mysql" | "sqlite", host, port, user, password, name, query, program, label }.

local kinds = { postgres = "postgres", postgresql = "postgres", pgsql = "postgres", mysql = "mysql", mariadb = "mysql", sqlite = "sqlite", sqlite3 = "sqlite" }
-- What psql understands. Others, such as Prisma's `schema`, would be an error.
local known = set("sslmode sslrootcert sslcert sslkey sslcrl options application_name target_session_attrs channel_binding gssencmode")

local function decode(s) return s and (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)) end
local function encode(s) return (s:gsub("[^%w%-%._~]", function(c) return ("%%%02X"):format(c:byte()) end)) end

-- Without the password, which nobody should see on the screen.
local function named(db)
  if db.kind == "sqlite" then db.label = db.name
  else db.label = (db.name ~= "" and db.name or db.user or db.kind) .. " on " .. (db.host or "localhost") end
  return db
end

local function parse_url(url)
  url = trim(url or "")
  local scheme, rest = url:match("^([%a][%w+]*):(.*)$")
  if not scheme or scheme:lower() == "file" then
    local path = scheme and rest:gsub("^//", "") or url
    path = path:gsub("%?.*$", "")
    if scheme or path:match("%.sqlite3?$") or path:match("%.db3?$") then return path ~= "" and named({ kind = "sqlite", name = path }) or nil end
    return nil
  end
  -- `postgresql+asyncpg` names a driver too.
  local family = scheme:lower():gsub("%+.*$", "")
  local kind = kinds[family]
  if not kind then return nil end
  if kind == "sqlite" then
    -- sqlite:a.db, sqlite://a.db and sqlite:///a.db are the same, and four slashes start a full path.
    local path = decode((rest:gsub("%?.*$", "")))
    if path:match("^///") then path = path:sub(4) elseif path:match("^//") then path = path:sub(3) end
    if path == "" or path == ":memory:" then return nil end
    return named({ kind = kind, name = path })
  end
  local place, query = rest:match("^//([^?]*)%??(.*)$")
  if not place then return nil end
  local where, name = place:match("^([^/]*)/?(.*)$")
  local who, address = where:match("^(.*)@([^@]*)$")
  local user, password = (who or ""):match("^([^:]*):?(.*)$")
  address = address or where
  local host, port = address:match("^(%[[^%]]*%]):?(%d*)$")
  if not host then host, port = address:match("^([^:]*):?(%d*)$") end
  if not host then return nil end
  local function some(s) if s ~= "" then return decode(s) end end
  return named({
    kind = kind, program = family == "mariadb" and "mariadb" or nil,
    host = some((host:gsub("[%[%]]", ""))), port = some(port), user = some(user), password = some(password), name = decode(name), query = query,
  })
end

-- The values of a .env file.
local function read_env(text, env)
  for line in lines(text) do
    local key, value = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
    if not key then key, value = line:match("^%s*export%s+([%w_]+)%s*=%s*(.-)%s*$") end
    if key then
      local single, double = value:match("^'([^']*)'"), value:match('^"([^"]*)"')
      if not single and not double then value = value:gsub("%s+#.*$", ""):gsub("^#.*$", "") end
      value = single or double or value
      if not single then value = value:gsub("%${([%w_]+)}", function(k) return env[k] or "" end) end
      env[key] = value
    end
  end
  return env
end

-- Laravel's way: a value for each part.
local function from_parts(env)
  local family = env.DB_CONNECTION
  local kind = kinds[family or ""]
  if not kind then return nil end
  local name = env.DB_DATABASE or ""
  if kind == "sqlite" then
    if name == ":memory:" then return nil end
    return named({ kind = kind, name = name ~= "" and name or "database/database.sqlite" })
  end
  local host, port = env.DB_HOST, env.DB_PORT
  -- With Laravel Sail the host is a container, which only other containers know by that name.
  if host == "mysql" or host == "pgsql" or host == "mariadb" then host, port = "127.0.0.1", env.FORWARD_DB_PORT or port end
  local function some(s) if s and s ~= "" then return s end end
  return named({ kind = kind, program = family == "mariadb" and "mariadb" or nil, host = some(host), port = some(port), user = some(env.DB_USERNAME), password = some(env.DB_PASSWORD), name = name, query = "" })
end

-- Every database the project and the settings name, with where each comes from.
local function databases()
  local found, seen, env = {}, {}, {}
  local function take(db, from)
    if not db then return end
    local key = db.kind .. "|" .. db.label .. "|" .. (db.port or "") .. "|" .. (db.user or "")
    if seen[key] then return end
    seen[key] = true
    add(found, { db = db, from = from })
  end
  local texts = (ven.read(".env") or "") .. "\0" .. (ven.read(".env.local") or "")
  read_env(ven.read(".env") or "", env)
  read_env(ven.read(".env.local") or "", env)
  take(from_parts(env), ".env")
  local keys = {}
  for key, value in pairs(env) do
    -- A file or an address of something else is no database.
    if (key:match("_UR[LI]$") or key:match("_DSN$")) and value:match("^%a[%w+]*:") then add(keys, key) end
  end
  table.sort(keys, function(a, b)
    if (a == "DATABASE_URL") ~= (b == "DATABASE_URL") then return a == "DATABASE_URL" end
    return a < b
  end)
  for _, key in ipairs(keys) do
    local db = parse_url(env[key])
    -- Prisma looks from its own folder.
    if db and db.kind == "sqlite" and not ven.exists(db.name) and ven.exists("prisma/" .. db.name) then db = named({ kind = "sqlite", name = "prisma/" .. db.name:gsub("^%./", "") }) end
    take(db, ".env " .. key)
  end
  local sure = #found
  for _, url in ipairs(ven.setting("databases") or {}) do take(parse_url(url), "config.toml") end
  for _, pattern in ipairs({ "**/*.sqlite", "**/*.sqlite3", "**/*.db" }) do
    for _, path in ipairs(ven.find(pattern)) do take(named({ kind = "sqlite", name = path }), "file") end
  end
  return found, sure, texts
end

-- The database you chose, and the .env it was chosen with. With another .env it counts no more.
local chosen, chosen_with

local function ask_for_one(texts, go)
  ven.ask("Database, such as postgres://me@localhost/shop or data.sqlite:", function(answer)
    local db = parse_url(answer)
    if not db then return ven.say("That is no address of a Postgres, MySQL or SQLite database", "bad") end
    chosen, chosen_with = db, texts
    go(db)
  end)
end

local function choose(found, texts, go)
  if #found == 0 then return ask_for_one(texts, go) end
  local items = {}
  for _, f in ipairs(found) do add(items, { title = f.db.label, note = f.db.kind .. ", " .. f.from }) end
  add(items, { title = "Another one…", note = "type its address" })
  ven.pick("Database", items, function(_, i)
    if not found[i] then return ask_for_one(texts, go) end
    chosen, chosen_with = found[i].db, texts
    go(chosen)
  end)
end

-- Calls `go` with the database to use, and asks which one if that is not clear.
local function with_database(go)
  local found, sure, texts = databases()
  if chosen and chosen_with == texts then return go(chosen) end
  if sure == 1 or #found == 1 then return go(found[1].db) end
  choose(found, texts, go)
end

function sql.choose()
  local found, _, texts = databases()
  choose(found, texts, function(db) ven.say("Statements go to " .. db.label .. " now", "good") end)
end

-- Whether it is on this computer.
local function is_local(db)
  local h = db.host
  return db.kind == "sqlite" or not h or h == "localhost" or h == "::1" or h:match("^127%.") ~= nil or h:sub(1, 1) == "/"
end

-- Programs -----------------------------------------------------------------------

local get = { psql = "brew install libpq", mysql = "brew install mysql-client", mariadb = "brew install mariadb", sqlite3 = "brew install sqlite" }

-- The program and its arguments. With `plain` it prints bare values for a list.
local function command_for(db, plain)
  if db.kind == "sqlite" then
    -- As a `file:` address, a file that is not there is an error and not a new database.
    local path = db.name:gsub("[%%?#]", function(c) return ("%%%02X"):format(c:byte()) end)
    if path:sub(1, 1) == "/" then path = "//" .. path end
    local c = { "sqlite3", "-init", "/dev/null", "-bail" }
    for _, a in ipairs(plain and { "-list", "-noheader" } or { "-box", "-nullvalue", "NULL", "-cmd", ".changes on" }) do add(c, a) end
    add(c, "file:" .. path .. "?mode=rw")
    return c
  end
  if db.kind == "postgres" then
    local host = db.host or ""
    if host:find(":", 1, true) then host = "[" .. host .. "]" elseif host:sub(1, 1) == "/" then host = encode(host) end
    local url = "postgresql://" .. (db.user and encode(db.user) .. "@" or "") .. host .. (db.port and ":" .. db.port or "") .. "/" .. encode(db.name)
    local params = { "connect_timeout=10" }
    for pair in (db.query or ""):gmatch("[^&]+") do if known[pair:match("^[^=]*")] then add(params, pair) end end
    url = url .. "?" .. table.concat(params, "&")
    local c = { "psql", "-X", "-w", "-v", "ON_ERROR_STOP=1", "-P", "pager=off" }
    for _, a in ipairs(plain and { "-q", "-A", "-t" } or { "-P", "null=NULL" }) do add(c, a) end
    for _, a in ipairs({ "-d", url, "-f", "-" }) do add(c, a) end
    return c
  end
  local c = { db.program or "mysql", "--connect-timeout=10", "--default-character-set=utf8mb4" }
  for _, a in ipairs(plain and { "--batch", "--skip-column-names" } or { "--table", "-vv" }) do add(c, a) end
  if db.host then
    add(c, "-h") add(c, db.host)
    -- For mysql, localhost is a socket and the port means nothing.
    if db.host == "localhost" and db.port and db.port ~= "3306" then add(c, "--protocol=tcp") end
  end
  if db.port then add(c, "-P") add(c, db.port) end
  if db.user then add(c, "-u") add(c, db.user) end
  if db.name ~= "" then add(c, "--database=" .. db.name) end
  return c
end

-- The run that goes on: its number and what it is.
local going

local function client(db, input, plain, done)
  if going then return ven.say("A statement still runs. Space a s stops it", "bad") end
  local command = command_for(db, plain)
  local program = command[1]
  if db.password and not db.password:find("\n", 1, true) then
    -- In the arguments every user of the computer could read it. The shell takes it from the first line.
    local wrapped = { "sh", "-c", 'IFS= read -r p; export PGPASSWORD="$p" MYSQL_PWD="$p"; exec "$@"', "venule" }
    for _, a in ipairs(command) do add(wrapped, a) end
    command, input = wrapped, db.password .. "\n" .. input
  end
  command.input, command.beside = input, true
  local mine = {}
  going = mine
  mine.id = ven.run(command, function(result)
    if going == mine then going = nil end
    if mine.stopped then return end
    if (result.code == -1 and result.err:find("could not start", 1, true)) or result.code == 127 then
      return ven.say(program .. " is missing: " .. get[program], "bad")
    end
    done(result)
  end)
end

function sql.stop()
  if not going then return ven.say("No statement runs") end
  going.stopped = true
  ven.stop(going.id)
  going = nil
  ven.say("Stopped")
end

-- Statements ---------------------------------------------------------------------

-- Finds the statements in a text and calls `each` with every one, until it answers true. Each has
-- the place it starts (`from`), its last one (`stop`), the one after its end (`to`), and `lead`
-- where the comments before it start. With `detail` it also has `bare`: the statement without
-- comments and with nothing in the quotes. That takes longer, so only the ones that run get it.
local function scan(text, kind, each, detail)
  local at, delimiter, size = 1, ";", #text
  local lead, from, bare, block, words, body, last
  local over = false
  -- What to look at inside a statement: quotes, comments, the end, and words where they count.
  local function marks(all) return "[" .. (all and "%a_" or "") .. "'\"`#$/%-" .. delimiter:sub(1, 1):gsub("%W", "%%%0") .. "]" end
  local some, every = marks(false), marks(true)
  local function finish(stop, to, command)
    over = each({ from = from, stop = stop, to = to, lead = lead or from, command = command, bare = bare and trim(table.concat(bare)) })
    lead, from = nil, nil
  end
  local function begin(pos)
    from, block, words, body, last = pos, 0, 0, false, nil
    bare = detail and {} or nil
  end
  -- Keeps count of `begin … end` in what makes a function or a trigger, where `;` ends no statement.
  local function word(w)
    words = words + 1
    if not body then
      body = words < 8 and (w == "trigger" or w == "function" or w == "procedure" or w == "event")
      return
    end
    if last == "end" and (w == "if" or w == "loop" or w == "while" or w == "repeat") then
      -- `end if` closes something that was not counted.
      block = block + 1
    elseif w == "begin" or (w == "case" and last ~= "end") then block = block + 1
    elseif w == "end" then block = math.max(block - 1, 0) end
    last = w
  end
  local making = false
  while at <= size and not over do
    if not from then
      at = text:find("%S", at)
      if not at then break end
      local two = text:sub(at, at + 1)
      local c = two:sub(1, 1)
      if two == "--" or (c == "#" and kind == "mysql") then
        lead, at = lead or at, text:find("\n", at, true) or size + 1
      elseif two == "/*" and text:sub(at + 2, at + 2) ~= "!" then
        lead = lead or at
        local _, z = text:find("*/", at + 2, true)
        at = (z or size) + 1
      elseif (c == "\\" and kind == "postgres") or (c == "." and kind == "sqlite") then
        -- A command of psql or sqlite3 is a line of its own.
        begin(at)
        at = text:find("\n", at, true) or size + 1
        bare = nil
        finish(at - 1, at, true)
      elseif (c == "d" or c == "D") and text:match("^[Dd][Ee][Ll][Ii][Mm][Ii][Tt][Ee][Rr]%s+%S", at) then
        delimiter = text:match("^%a+%s+(%S+)", at)
        some, every = marks(false), marks(true)
        lead, at = nil, text:find("\n", at, true) or size + 1
      elseif text:sub(at, at + #delimiter - 1) == delimiter then
        at = at + #delimiter
      else
        begin(at)
        making = (c == "c" or c == "C") and text:match("^%a+", at):lower() == "create"
      end
    else
      local c = text:sub(at, at)
      if c == delimiter:sub(1, 1) and text:sub(at, at + #delimiter - 1) == delimiter and (delimiter ~= ";" or block == 0) then
        finish(at - 1, at + #delimiter)
        at = at + #delimiter
      else
        local z
        if c == "'" or c == '"' or c == "`" then
          local escapes = c ~= "`" and (kind == "mysql" or (c == "'" and text:sub(at - 1, at - 1):match("[eE]") and not text:sub(at - 2, at - 2):match("[%w_]")))
          if escapes then
            z = at + 1
            while true do
              z = text:find("[\\" .. c .. "]", z)
              if not z or text:sub(z, z) == c then break end
              z = z + 2
            end
          else
            z = text:find(c, at + 1, true)
          end
          z = z or size
          if bare then add(bare, c .. c) end
        elseif (c == "-" and text:sub(at + 1, at + 1) == "-") or (c == "#" and kind == "mysql") then
          z = (text:find("\n", at, true) or size + 1) - 1
          if bare then add(bare, " ") end
        elseif c == "/" and text:sub(at + 1, at + 1) == "*" then
          local _, e = text:find("*/", at + 2, true)
          z = e or size
          if bare then add(bare, " ") end
        elseif c == "$" and kind == "postgres" and not text:sub(at - 1, at - 1):match("[%w_]") and (text:match("^%$%$", at) or text:match("^%$[%a_\128-\255][%w_\128-\255]*%$", at)) then
          local mark = text:match("^%$[^$]*%$", at)
          local _, e = text:find(mark, at + #mark, true)
          z = e or size
          if bare then add(bare, "''") end
        elseif making and c:match("[%a_]") then
          local w = text:match("^[%w_]+", at)
          word(w:lower())
          z = at + #w - 1
          if bare then add(bare, w) end
        else
          z = (text:find(making and every or some, at + 1) or size + 1) - 1
          if bare then add(bare, text:sub(at, z)) end
        end
        at = z + 1
      end
    end
  end
  if from and not over then finish(size, size + 1) end
end

-- Completes a statement that `scan` found: its text, its row and its column.
local function complete(s, text, kind)
  local row, start = 1, 1
  while true do
    local n = text:find("\n", start, true)
    if not n or n >= s.from then break end
    row, start = row + 1, n + 1
  end
  s.text, s.row, s.col = trim(text:sub(s.from, s.stop)), row, s.from - start + 1
  if s.command then s.bare = s.text else scan(text:sub(s.from, s.stop), kind, function(x) s.bare = x.bare return true end, true) end
  -- A `;` inside of it, or another delimiter.
  s.bare = s.bare or s.text
  return s
end

-- The first word, and whether some word is in the statement.
local function first_word(s) return (s.bare:match("^[%s(]*([%a_]+)") or ""):lower() end
local function has(bare, word) return bare:lower():find("%f[%w_]" .. word .. "%f[^%w_]") ~= nil end

local reads = set("select show explain describe desc values table with")

local function only_reads(s)
  if s.command then return s.text:match("^\\d") ~= nil or s.text:match("^\\l") ~= nil or s.text:match("^%.schema") ~= nil or s.text:match("^%.tables") ~= nil end
  local w = first_word(s)
  if w == "pragma" then return not s.bare:find("=", 1, true) end
  if not reads[w] then return false end
  for _, x in ipairs({ "insert", "update", "delete", "merge", "into" }) do
    -- `for update` only locks.
    local bare = x == "update" and s.bare:lower():gsub("for%s+no%s+key%s+update", ""):gsub("for%s+update", "") or s.bare
    if has(bare, x) then return false end
  end
  return true
end

-- What to ask before a statement runs, or nothing.
local function danger(s)
  if s.command then return (s.text:match("^\\!") or s.text:match("^%.sh") or s.text:match("^%.sy")) and "a shell command" or nil end
  local w = first_word(s)
  if w == "drop" then return "DROP " .. (s.bare:match("^%a+%s+(%a+)") or ""):upper() end
  if w == "truncate" then return "TRUNCATE" end
  if w == "alter" and has(s.bare, "drop") then return "ALTER … DROP" end
  if w ~= "update" and w ~= "delete" and not (w == "with" or w == "explain") then return nil end
  for _, x in ipairs({ "delete", "update" }) do
    if (w == x or (w ~= "update" and w ~= "delete" and has(s.bare, x) and not only_reads(s))) and not has(s.bare, "where") then return x:upper() .. " without WHERE" end
  end
end

-- Adds a limit to a query that has none, so that a large table does not come as a whole.
local function limited(s, most)
  if s.command or most < 1 or not only_reads(s) then return nil end
  local w = first_word(s)
  if w ~= "select" and w ~= "with" then return nil end
  local top = s.bare:gsub("%b()", " ")
  for _, x in ipairs({ "limit", "fetch", "for", "into", "lock", "procedure", "offset" }) do if has(top, x) then return nil end end
  return s.text .. "\nLIMIT " .. most
end

-- The input for the client, and which of its lines belong to which statement.
local function input_for(list, kind, before)
  local out, row = {}, 1
  for _, s in ipairs(list) do
    s.sent = row
    local body = (before or "") .. (s.send or s.text)
    if s.command then body = s.text
    elseif kind == "mysql" and s.bare:find(";", 1, true) then body = "DELIMITER ;;\n" .. body .. "\n;;\nDELIMITER ;"
    else body = body .. "\n;" end
    add(out, body)
    for _ in body:gmatch("\n") do row = row + 1 end
    row = row + 1
  end
  return table.concat(out, "\n") .. "\n"
end

-- Results ------------------------------------------------------------------------

-- What went wrong: the message, the statement, the row in it (from 1), and the text the client points at.
local function failure(db, err, list)
  local function sent_at(row)
    local found = list[1]
    for _, s in ipairs(list) do if s.sent <= row then found = s end end
    return found
  end
  if db.kind == "postgres" then
    local at, message = err:match("<stdin>:(%d+): %u+:%s+([^\n]*)")
    if not at then return nil end
    local s = sent_at(tonumber(at))
    local row, shown, marks = err:match("\nLINE (%d+): ([^\n]*)\n([ ]*)%^")
    local hint = err:match("\nHINT:%s+([^\n]*)")
    if hint then message = message .. "\n" .. hint end
    if not row then return message, s, 1 end
    local col = #marks - #("LINE " .. row .. ": ")
    -- psql counts characters and shows a part of a long line.
    local part = shown:gsub("^%.%.%.", ""):gsub("%.%.%.$", "")
    if part ~= shown then
      if shown:sub(1, 3) == "..." then col = col - 3 end
    end
    return message, s, tonumber(row), { part = part, col = col }
  end
  if db.kind == "mysql" then
    local at, message = err:match("ERROR %d+ %(%w+%) at line (%d+): (.*)$")
    if not at then return nil end
    -- The limit is ours, and what the manual is for everybody knows.
    message = trim(message:gsub("%s*LIMIT %d+'", "'"):gsub("^You have an error in your SQL syntax;.- to use near", "Syntax error near"))
    local s = sent_at(tonumber(at))
    local inside = message:match(" at line (%d+)")
    local near = message:match("near '(.*)' at line %d+") or message:match("[Cc]olumn '([^']*)'") or message:match("[Tt]able '([^']*)'")
    return (message:gsub(" at line %d+$", "")), s, tonumber(inside or 1), { word = near and near:match("^[^\n]*") }
  end
  local message = err:match("[^\n]* error near line %d+: ([^\n]*)")
  local at = err:match(" near line (%d+):")
  if not at then return nil end
  local near = message:match('near "(.-)": syntax') or message:match("no such %w+: ([^\n]*)")
  return message, sent_at(tonumber(at)), 1, { word = near }
end

-- A place in the statement as a row and a column in the file.
local function place(s, row, hint, base)
  local rows = {}
  for l in lines(s.text) do add(rows, l) end
  local col, to
  if hint and hint.part then
    local start = rows[row] and rows[row]:find(hint.part, 1, true)
    if start then
      -- From characters to bytes.
      local b = start
      for _ = 1, hint.col do
        b = b + 1
        while (rows[row]:byte(b) or 0) >= 128 and rows[row]:byte(b) < 192 do b = b + 1 end
      end
      col = b
      to = (rows[row]:match("^[%w_\128-\255]+()", b)) or b + 1
    end
  elseif hint and hint.word and hint.word ~= "" then
    local word = hint.word:match("[^%.]*$") ~= "" and #hint.word < 60 and hint.word or hint.word:sub(1, 60)
    for r = row, #rows do
      local a, z = rows[r]:find(word, 1, true)
      if not a then a, z = rows[r]:find(word:match("[^%.]*$"), 1, true) end
      if a and z >= a then row, col, to = r, a, z + 1 break end
    end
  end
  row = math.min(row, math.max(#rows, 1))
  local shift = 0
  if row == 1 then shift = s.col - 1 end
  return base + s.row + row - 2, col and col + shift, to and to + shift
end

-- What the client printed, without what it repeats, and how many rows it says there were.
local function tidy(db, out)
  local list, rows, changed, echo = {}, nil, nil, false
  for line in lines(out) do
    if db.kind == "mysql" then
      if line == "--------------" then echo = not echo
      elseif not echo and line ~= "Bye" and not line:match("^Reading table information") then
        local n = line:match("^(%d+) rows? in set") or (line:match("^Empty set") and "0")
        if n then rows = tonumber(n) end
        n = line:match("^Query OK, (%d+) rows? affected")
        if n then changed = tonumber(n) end
        if not line:match("^Rows matched:") and (line ~= "" or (list[#list] or "") ~= "") then add(list, line) end
      end
    elseif db.kind == "sqlite" then
      local n = line:match("^changes: (%d+)%s+total_changes: %d+$")
      if n then changed = tonumber(n) else add(list, line) end
    else
      local n = line:match("^%((%d+) rows?%)$")
      if n then rows = tonumber(n) end
      n = line:match("^INSERT %d+ (%d+)$") or line:match("^UPDATE (%d+)$") or line:match("^DELETE (%d+)$") or line:match("^MERGE (%d+)$")
      if n then changed = tonumber(n) end
      add(list, line)
    end
  end
  while list[#list] == "" do list[#list] = nil end
  if db.kind == "sqlite" and list[1] and list[1]:match("^┌") then
    -- With a value of several lines there is a rule below every row, also below the names.
    local rules, texts = 0, 0
    for _, line in ipairs(list) do
      if line:match("^├") then rules = rules + 1 elseif line:match("^│") then texts = texts + 1 end
    end
    rows = rules > 1 and rules or texts - 1
  end
  return list, rows, changed
end

local writes = set("insert update delete replace merge with")

local function rows_text(n) return n .. (n == 1 and " row" or " rows") end

local function show(db, list, result, path, base, most)
  local out, rows, changed = tidy(db, result.out)
  local err = trim(result.err:gsub("[^\n]*Using a password on the command line[^\n]*\n?", ""))
  if result.code ~= 0 then
    local message, s, row, hint = failure(db, err, list)
    if #out > 0 then add(out, "") end
    for l in lines(err) do add(out, l) end
    ven.panel(db.label, out, s and "keep" or "show")
    if not s then
      if err:find("unable to open database", 1, true) then return ven.say("There is no database " .. db.name, "bad") end
      return ven.say(err ~= "" and err:match("^[^\n]*") or "It did not work", "bad")
    end
    local r, col, to = place(s, row, hint, base)
    if path ~= "" then ven.problems("database", { { path = path, row = r, col = col, end_col = to, message = message } }) end
    return ven.say("Line " .. r .. ": " .. message:match("^[^\n]*"), "bad")
  end
  -- Notices and warnings.
  if err ~= "" then
    local all = {}
    for l in lines(err) do add(all, l) end
    if #out > 0 then add(all, "") end
    for _, l in ipairs(out) do add(all, l) end
    out = all
  end
  local where = " (" .. db.label .. ")"
  local one_change = #list == 1 and changed and writes[first_word(list[1])]
  if #out == 0 then
    local reading = true
    for _, s in ipairs(list) do reading = reading and only_reads(s) end
    if #list == 1 and reading then return ven.say("No rows" .. where) end
    if one_change then return ven.say(rows_text(changed) .. " changed" .. where, "good") end
    return ven.say("Done" .. where, "good")
  end
  if #out == 1 and #list == 1 and out[1]:match("^Query OK") and not one_change then return ven.say("Done" .. where, "good") end
  if one_change and #out == 1 then return ven.say(rows_text(changed) .. " changed" .. where, "good") end
  ven.panel(db.label, out)
  if #list > 1 then return ven.say(#list .. " statements are done" .. where, "good") end
  if list[1].send and rows and rows >= most then return ven.say("Only the first " .. most .. " rows" .. where) end
  ven.say((rows and rows_text(rows) or "Done") .. where, "good")
end

-- Running ------------------------------------------------------------------------

local too_much = "That is too much to run from here. :! with psql, mysql or sqlite3 runs a whole file"

-- The statements that are meant: the selected ones, or the one at the cursor. `base` is the row
-- the text starts in.
local function meant(file, kind)
  local chosen_text = file:selection()
  if chosen_text then
    if #chosen_text.text > 100000 then return nil end
    local list = {}
    scan(chosen_text.text, kind, function(s) add(list, s) end)
    for _, s in ipairs(list) do
      complete(s, chosen_text.text, kind)
      if s.row == 1 then s.col = s.col + chosen_text.col - 1 end
    end
    return list, chosen_text.row
  end
  -- In a large file it reads only what is around the cursor, from where a statement seems to start.
  local cursor, first, before = file:cursor(), 1, 0
  for r = cursor.row, 2, -1 do
    local line = file:line(r)
    before = before + #line
    if before > 60000 and line:match("^[%a%-]") and file:line(r - 1):match(";%s*$") then first = r break end
  end
  local rows, line_start, after = {}, 1, 0
  for r = first, file:rows() do
    local line = file:line(r)
    add(rows, line)
    if r < cursor.row then line_start = line_start + #line + 1 else after = after + #line end
    if after > 200000 then break end
  end
  local text = table.concat(rows, "\n")
  local at = line_start + cursor.col - 1
  local found
  scan(text, kind, function(s)
    -- Between two statements the one before is meant, unless the next one starts in this line.
    if found and at < s.lead and (found.to > line_start or text:sub(at, s.lead - 1):find("\n", 1, true)) then return true end
    found = s
    return at < s.to
  end)
  if not found then return {}, 1 end
  return { complete(found, text, kind) }, first
end

local function sure(question, go)
  ven.pick(question, { "No", "Yes, run it" }, function(_, i) if i == 2 then go() else ven.say("Nothing was run") end end)
end

function sql.run_here(file)
  with_database(function(db)
    local list, base = meant(file, db.kind)
    if not list then return ven.say(too_much, "bad") end
    if #list == 0 then return ven.say("There is no statement here") end
    local most = tonumber(ven.setting("rows")) or 500
    local worst, writes
    for _, s in ipairs(list) do
      s.send = limited(s, most)
      worst = worst or danger(s)
      if not only_reads(s) then writes = writes or first_word(s):upper() end
    end
    local function go()
      ven.problems("database", {})
      ven.say("Running on " .. db.label .. "…")
      client(db, input_for(list, db.kind), false, function(result) show(db, list, result, file.path, base, most) end)
    end
    if worst then return sure("Run " .. worst .. " on " .. db.label .. "?", go) end
    if writes and not is_local(db) then return sure("Change data with " .. writes .. " on " .. db.label .. "?", go) end
    go()
  end)
end

local explained = set("select insert update delete with replace merge values table")

function sql.plan_here(file)
  with_database(function(db)
    local list, base = meant(file, db.kind)
    if not list then return ven.say(too_much, "bad") end
    if #list ~= 1 then return ven.say(#list == 0 and "There is no statement here" or "Select only one statement") end
    local s = list[1]
    if s.command or not explained[first_word(s)] then return ven.say("Only queries and changes of data have a plan") end
    -- Without ANALYZE nothing is run.
    local before = db.kind == "sqlite" and "EXPLAIN QUERY PLAN\n" or "EXPLAIN\n"
    ven.problems("database", {})
    client(db, input_for(list, db.kind, before), false, function(result)
      -- The word before is a line of its own, which the file does not have.
      if result.code ~= 0 then
        result.err = result.err:gsub("\nLINE (%d+)(: [^\n]*\n)", function(n, rest) return "\nLINE " .. math.max(tonumber(n) - 1, 1) .. rest end)
          :gsub(" at line (%d+)\n", function(n) return " at line " .. math.max(tonumber(n) - 1, 1) .. "\n" end)
        return show(db, list, result, file.path, base, 0)
      end
      ven.panel("Plan on " .. db.label, (tidy(db, result.out)))
    end)
  end)
end

-- Tables -------------------------------------------------------------------------

local function describe(db, name)
  local parts = {}
  for part in name:gmatch("[^%.]+") do add(parts, part) end
  local text
  if db.kind == "postgres" then
    -- A name in capitals needs quotes, and the others are the same with them.
    for i, p in ipairs(parts) do parts[i] = '"' .. p .. '"' end
    text = "\\d+ " .. table.concat(parts, ".") .. "\n"
  elseif db.kind == "mysql" then
    for i, p in ipairs(parts) do parts[i] = "`" .. p .. "`" end
    local quoted = table.concat(parts, ".")
    text = "DESCRIBE " .. quoted .. ";\nSHOW INDEX FROM " .. quoted .. ";\n"
  else
    text = "SELECT sql || ';' FROM sqlite_master WHERE tbl_name = '" .. parts[#parts] .. "' COLLATE NOCASE AND sql IS NOT NULL ORDER BY type = 'table' DESC, name;\n"
  end
  client(db, text, db.kind == "sqlite", function(result)
    local out = tidy(db, result.out)
    if result.code ~= 0 or #out == 0 then
      local err = trim(result.err):gsub("^psql:<stdin>:%d+: %u*:?%s*", "")
      return ven.say(err ~= "" and err:match("^[^\n]*") or "There is no table " .. name .. " in " .. db.label, "bad")
    end
    ven.panel(name .. " (" .. db.label .. ")", out)
  end)
end

-- The table that a name in the statement stands for: `u` in `from users u`, or `users` in `users.id`.
local function table_named(name, bare)
  local first = name:match("^[^%.]+")
  local function find(alias)
    for _, before in ipairs({ "from", "join", "into", "update", "using", "," }) do
      local start = before == "," and "," or "%f[%w_]" .. before
      for t, a in bare:gmatch(start .. "%s+([%w_%.\128-\255]+)%s+([%w_\128-\255]+)") do
        if a:lower() == "as" then a = bare:match(start .. "%s+" .. t:gsub("%.", "%%.") .. "%s+[aA][sS]%s+([%w_\128-\255]+)") or a end
        if a:lower() == alias then return t end
      end
    end
  end
  -- Words of the language are written in both cases.
  bare = bare:gsub("%a+", function(w) local l = w:lower() if l == "from" or l == "join" or l == "into" or l == "update" or l == "using" then return l end end)
  local whole = find(first:lower())
  if whole then return whole end
  if name ~= first then
    for _, before in ipairs({ "from", "join", "into", "update" }) do
      for t in bare:gmatch("%f[%w_]" .. before .. "%s+([%w_%.\128-\255]+)") do
        if t:lower() == first:lower() then return t end
        if t:lower():match("[^%.]*$") == first:lower() then return t end
      end
    end
  end
  return name
end

local no_tables = set("select from where join left right inner outer on and or not in is null as insert into values update set delete create table drop alter order group by having limit union all distinct with case when then else end exists")

function sql.describe_here(file)
  local at = file:cursor()
  local line = file:line(at.row) or ""
  local name
  for a, w, z in line:gmatch('()([%w_%.`"\128-\255]+)()') do if a <= at.col and at.col < z then name = w end end
  local quoted = name and name:find('[`"]')
  name = name and name:gsub('[`"]', ""):gsub("^%.+", ""):gsub("%.+$", "")
  if not name or name == "" or name:match("^%d") or (not quoted and no_tables[name:lower()]) then return ven.say("The cursor is not on a table. Space a t lists them") end
  with_database(function(db)
    local list = meant(file, db.kind)
    if list and list[1] and not quoted then name = table_named(name, list[1].bare) end
    -- Postgres makes names without quotes small.
    if db.kind == "postgres" and not quoted then name = name:lower() end
    describe(db, name)
  end)
end

local list_tables = {
  postgres = [[SELECT CASE WHEN n.nspname = 'public' THEN '' ELSE n.nspname || '.' END || c.relname, CASE c.relkind WHEN 'v' THEN 'view' WHEN 'm' THEN 'materialized view' WHEN 'f' THEN 'foreign table' ELSE 'table' END
FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f') AND NOT c.relispartition AND n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
ORDER BY n.nspname <> 'public', 1;
]],
  mysql = "SHOW FULL TABLES;\n",
  sqlite = "SELECT name, type FROM sqlite_master WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite_%' ORDER BY name;\n",
}

function sql.tables()
  with_database(function(db)
    client(db, list_tables[db.kind], true, function(result)
      if result.code ~= 0 then
        local err = trim(result.err)
        if err:find("unable to open database", 1, true) then return ven.say("There is no database " .. db.name, "bad") end
        return ven.say(err ~= "" and err:match("^[^\n]*") or "It did not work", "bad")
      end
      local items = {}
      for line in lines(result.out) do
        local name, kind = line:match("^(.-)[|\t]([^|\t]*)$")
        if name then add(items, { title = name, note = (kind:lower():gsub("^base ", "")) }) end
      end
      if #items == 0 then return ven.say(db.label .. " has no tables yet") end
      ven.pick("Tables of " .. db.label, items, function(item) describe(db, item.title) end)
    end)
  end)
end

return sql
