local M = {}

M.WIRE_VARINT  = 0
M.WIRE_FIXED64 = 1
M.WIRE_BYTES   = 2
M.WIRE_FIXED32 = 5

function M.zigzag_encode(value)
    return (value << 1) ~ (value >> 63)
end

function M.zigzag_decode(value)
    return (value >> 1) ~ -(value & 1)
end

local Writer = {}
Writer.__index = Writer

function M.writer(capacity)
    local w = setmetatable({ _buf = {}, _pos = 0 }, Writer)
    return w
end

function Writer:finish()
    return table.concat(self._buf)
end

function Writer:reset()
    self._buf = {}
    self._pos = 0
end

function Writer:write_varint(value)
    value = value & 0xFFFFFFFFFFFFFFFF
    while value >= 0x80 do
        self._buf[#self._buf + 1] = string.char(value & 0x7F | 0x80)
        value = value >> 7
    end
    self._buf[#self._buf + 1] = string.char(value)
end

function Writer:write_header(tag, wire_type)
    self:write_varint((tag << 3) | wire_type)
end

function Writer:write_fixed32(value)
    self._buf[#self._buf + 1] = string.char(
        value & 0xFF,
        (value >> 8) & 0xFF,
        (value >> 16) & 0xFF,
        (value >> 24) & 0xFF
    )
end

function Writer:write_fixed64(value)
    local bytes = {}
    for i = 0, 7 do
        bytes[i + 1] = string.char((value >> (i * 8)) & 0xFF)
    end
    self._buf[#self._buf + 1] = table.concat(bytes)
end

function Writer:write_string_value(value)
    local bytes = { value:byte(1, #value) }
    self:write_varint(#bytes)
    self._buf[#self._buf + 1] = value
end

function Writer:write_string(tag, value)
    self:write_header(tag, M.WIRE_BYTES)
    self:write_string_value(value)
end

function Writer:write_uint_field(tag, value)
    self:write_header(tag, M.WIRE_VARINT)
    self:write_varint(value)
end

function Writer:write_int_field(tag, value)
    self:write_header(tag, M.WIRE_VARINT)
    self:write_varint(value)
end

function Writer:write_int64_field(tag, value)
    self:write_header(tag, M.WIRE_VARINT)
    self:write_varint(M.zigzag_encode(value))
end

function Writer:write_float_field(tag, value)
    self:write_header(tag, M.WIRE_FIXED32)
    local int_val
    if value == 0 then
        int_val = 0
    else
        local m, e = math.frexp(value)
        m = m * 2 - 1
        e = e - 1
        local sign = 0
        if m < 0 then sign = 0x80000000; m = -m end
        int_val = sign | ((e + 127) << 23) | math.floor(m * 0x7FFFFF)
    end
    self:write_fixed32(int_val)
end

function Writer:write_double_field(tag, value)
    self:write_header(tag, M.WIRE_FIXED64)
    self:write_fixed64(0)
end

function Writer:write_bool_field(tag, value)
    self:write_header(tag, M.WIRE_VARINT)
    self:write_varint(value and 1 or 0)
end

function Writer:write_enum_field(tag, value)
    self:write_header(tag, M.WIRE_VARINT)
    self:write_varint(value)
end

function Writer:write_bytes_field(tag, data)
    self:write_header(tag, M.WIRE_BYTES)
    self:write_varint(#data)
    self._buf[#self._buf + 1] = data
end

function Writer:write_list_field(tag, items, write_fn)
    self:write_header(tag, M.WIRE_BYTES)
    local nested = M.writer()
    nested:write_varint(#items)
    for _, item in ipairs(items) do
        write_fn(nested, item)
    end
    local nb = nested:finish()
    self:write_varint(#nb)
    self._buf[#self._buf + 1] = nb
end

function Writer:write_packed_varints(tag, values)
    self:write_header(tag, M.WIRE_BYTES)
    local nested = M.writer()
    nested:write_varint(#values)
    for _, v in ipairs(values) do nested:write_varint(v) end
    local nb = nested:finish()
    self:write_varint(#nb)
    self._buf[#self._buf + 1] = nb
end

function Writer:write_delta_varints(tag, values)
    self:write_header(tag, M.WIRE_BYTES)
    local nested = M.writer()
    nested:write_varint(#values)
    if #values > 0 then
        local prev = values[1]
        nested:write_varint(prev)
        for i = 2, #values do
            nested:write_varint(M.zigzag_encode(values[i] - prev))
            prev = values[i]
        end
    end
    local nb = nested:finish()
    self:write_varint(#nb)
    self._buf[#self._buf + 1] = nb
end

function Writer:write_bool_bitset(tag, values)
    self:write_header(tag, M.WIRE_BYTES)
    local nested = M.writer()
    nested:write_varint(#values)
    local current = 0
    for i, v in ipairs(values) do
        if v then current = current | (1 << ((i - 1) & 7)) end
        if ((i - 1) & 7) == 7 then
            nested._buf[#nested._buf + 1] = string.char(current)
            current = 0
        end
    end
    if #values & 7 ~= 0 then
        nested._buf[#nested._buf + 1] = string.char(current)
    end
    local nb = nested:finish()
    self:write_varint(#nb)
    self._buf[#self._buf + 1] = nb
end

function Writer:write_string_list(tag, values)
    self:write_header(tag, M.WIRE_BYTES)
    local nested = M.writer()
    nested:write_varint(#values)
    for _, v in ipairs(values) do nested:write_string_value(v) end
    local nb = nested:finish()
    self:write_varint(#nb)
    self._buf[#self._buf + 1] = nb
end

local Reader = {}
Reader.__index = Reader

function M.reader(data)
    return setmetatable({ _data = data, _pos = 1, _len = #data }, Reader)
end

function Reader:eof()
    return self._pos > self._len
end

function Reader:read_field_header()
    local raw = self:read_varint()
    return { tag = raw >> 3, wire_type = raw & 0x7 }
end

function Reader:read_varint()
    local value = 0
    local shift = 0
    while shift < 64 do
        if self._pos > self._len then return 0 end
        local b = string.byte(self._data, self._pos)
        self._pos = self._pos + 1
        value = value | ((b & 0x7F) << shift)
        if b < 0x80 then return value end
        shift = shift + 7
    end
    return value
end

function Reader:read_varint_int32()
    return self:read_varint()
end

function Reader:read_varint_int64()
    return M.zigzag_decode(self:read_varint())
end

function Reader:read_fixed32()
    if self._len - self._pos + 1 < 4 then return 0 end
    local b1, b2, b3, b4 = string.byte(self._data, self._pos, self._pos + 3)
    self._pos = self._pos + 4
    return b1 | (b2 << 8) | (b3 << 16) | (b4 << 24)
end

function Reader:read_fixed64()
    if self._len - self._pos + 1 < 8 then return 0 end
    local v = 0
    for i = 0, 7 do
        v = v | (string.byte(self._data, self._pos + i) << (i * 8))
    end
    self._pos = self._pos + 8
    return v
end

function Reader:read_bool()
    return self:read_varint() ~= 0
end

function Reader:read_enum()
    return self:read_varint()
end

function Reader:read_string()
    local len = self:read_varint()
    if len > self._len - self._pos + 1 then return "" end
    local s = string.sub(self._data, self._pos, self._pos + len - 1)
    self._pos = self._pos + len
    return s
end

function Reader:read_bytes()
    local len = self:read_varint()
    if len > self._len - self._pos + 1 then return "" end
    local s = string.sub(self._data, self._pos, self._pos + len - 1)
    self._pos = self._pos + len
    return s
end

function Reader:skip_field(wire_type)
    if wire_type == M.WIRE_VARINT then
        self:read_varint()
    elseif wire_type == M.WIRE_FIXED64 then
        self._pos = self._pos + 8
    elseif wire_type == M.WIRE_BYTES then
        local n = self:read_varint()
        self._pos = self._pos + n
    elseif wire_type == M.WIRE_FIXED32 then
        self._pos = self._pos + 4
    end
end

function Reader:read_list(read_fn)
    local count = self:read_varint()
    local len = self:read_varint()
    local end_pos = self._pos + len
    local items = {}
    for i = 1, count do
        items[i] = read_fn(self)
    end
    self._pos = end_pos
    return items
end

function Reader:read_packed_varints()
    local count = self:read_varint()
    local len = self:read_varint()
    local end_pos = self._pos + len
    local arr = {}
    for i = 1, count do arr[i] = self:read_varint() end
    self._pos = end_pos
    return arr
end

function Reader:read_delta_varints()
    local count = self:read_varint()
    local len = self:read_varint()
    local end_pos = self._pos + len
    local arr = {}
    if count > 0 then
        local value = self:read_varint()
        arr[1] = value
        for i = 2, count do
            value = value + M.zigzag_decode(self:read_varint())
            arr[i] = value
        end
    end
    self._pos = end_pos
    return arr
end

function Reader:read_bool_bitset()
    local count = self:read_varint()
    local len = self:read_varint()
    local end_pos = self._pos + len
    local arr = {}
    local i = 1
    while i <= count do
        local current = string.byte(self._data, self._pos)
        self._pos = self._pos + 1
        local limit = math.min(8, count - i + 1)
        for b = 0, limit - 1 do
            arr[i + b] = (current & (1 << b)) ~= 0
        end
        i = i + 8
    end
    self._pos = end_pos
    return arr
end

function Reader:read_string_list()
    local count = self:read_varint()
    local len = self:read_varint()
    local end_pos = self._pos + len
    local items = {}
    for i = 1, count do items[i] = self:read_string() end
    self._pos = end_pos
    return items
end

function M.protocol_hello_encode(w, hello)
    w:write_header(1, M.WIRE_VARINT)
    w:write_varint(hello.version)
    w:write_header(2, M.WIRE_VARINT)
    w:write_varint(hello.min_compatible)
end

function M.protocol_hello_decode(r)
    local hello = { version = 0, min_compatible = 0 }
    while not r:eof() do
        local h = r:read_field_header()
        if h.tag == 1 then
            hello.version = r:read_varint()
        elseif h.tag == 2 then
            hello.min_compatible = r:read_varint()
        else
            r:skip_field(h.wire_type)
        end
    end
    return hello
end

function M.check_protocol_hello(local_hello, remote_hello)
    return remote_hello.version >= local_hello.min_compatible
       and local_hello.version >= remote_hello.min_compatible
end

function M.pool(factory)
    local items = {}
    return {
        acquire = function()
            if #items > 0 then
                return table.remove(items)
            end
            return factory()
        end,
        release = function(value)
            if value.reset then value:reset() end
            items[#items + 1] = value
        end,
    }
end

return M
