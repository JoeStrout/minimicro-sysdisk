// zipUtil: make and read zip archives, entirely in memory.
//
// A zip archive is held in a RawData.  Its contents are a list of entries,
// each a map with:
//	name: the path within the archive, with "/" between folders,
//	      e.g. "lib/util.ms".  A folder's name ends in "/".
//	data: the file's bytes, as a RawData (null for a folder)
//	date: when it was last changed, as "YYYY-MM-DD hh:mm:ss"
//	      (optional when packing)
//
// pack and unpack convert between the two.  packFolder and unpackToFolder
// do the same, but read or write real files on a disk.  For example:
//
//	import "zipUtil"
//	zip = zipUtil.packFolder("/usr/myGame")
//	file.saveRaw "/usr/myGame.zip", zip
//
// A zip file is simple: each file's (compressed) bytes, each after a short
// header giving its name and size, then a directory listing every file
// again, then a short record saying where that directory is.  All numbers
// are little-endian, which is how RawData reads and writes them by default.
// The compression itself (DEFLATE) and the checksum (CRC-32) are the only
// parts done by raylib, in the three small functions just below.

// Compress bytes with DEFLATE, as zip does; returns a RawData, or null.
_compress = function(data)
	return raylib.CompressData(data)
end function

// Undo _compress; returns a RawData, or null if the data is damaged.
_decompress = function(data)
	return raylib.DecompressData(data)
end function

// The CRC-32 checksum of some bytes, as a number from 0 to 2^32-1.
_crc32 = function(data)
	crc = raylib.ComputeCRC32(data)
	if crc < 0 then crc += 4294967296	// (raylib gives it as a signed number)
	return crc
end function

// Each kind of record begins with its own 4-byte "signature".
LOCAL_SIG = 67324752	// 0x04034B50, "PK" 3 4: a file's own header
CENTRAL_SIG = 33639248	// 0x02014B50, "PK" 1 2: its entry in the directory
END_SIG = 101010256		// 0x06054B50, "PK" 5 6: the end record

STORED = 0		// method: bytes kept as they are
DEFLATED = 8	// method: bytes compressed with DEFLATE

// A string's bytes in UTF-8, as a RawData.
_utf8 = function(s)
	rd = new RawData
	rd.resize s.len * 4		// (room for the widest characters)
	rd.resize rd.setUtf8(0, s)
	return rd
end function

// Zip stores dates the way MS-DOS did: two 16-bit numbers, one for the time
// (to the nearest 2 seconds) and one for the date (from 1980 on).
_dosTimeAndDate = function(date)
	if not date isa string or date.len < 19 then return [0, 33]	// 1980-01-01
	year = val(date[0:4]); month = val(date[5:7]); day = val(date[8:10])
	hour = val(date[11:13]); minute = val(date[14:16]); second = val(date[17:19])
	if year < 1980 then return [0, 33]
	time = hour * 2048 + minute * 32 + floor(second / 2)
	date = (year - 1980) * 512 + month * 32 + day
	return [time, date]
end function

// The other way: a time and date from a zip file, as "YYYY-MM-DD hh:mm:ss".
_dateString = function(time, date)
	pad = function(n)
		return ("0" + n)[-2:]
	end function
	year = floor(date / 512) + 1980
	month = floor(date / 32) % 16
	day = date % 32
	hour = floor(time / 2048)
	minute = floor(time / 32) % 64
	second = (time % 32) * 2
	return year + "-" + pad(month) + "-" + pad(day) + " " +
	  pad(hour) + ":" + pad(minute) + ":" + pad(second)
end function

// Write the header for one file at position pos: the local one before its
// bytes, or (if central) its entry in the directory at the end.  The two
// share most of their fields; the directory entry has a few more.
// Returns the position just after it.
_writeHeader = function(out, pos, rec, central)
	if central then
		out.setUint pos, CENTRAL_SIG
		out.setUshort pos + 4, 20	// made by: zip version 2.0
		pos += 2					// (the rest is shifted 2 bytes along)
	else
		out.setUint pos, LOCAL_SIG
	end if
	out.setUshort pos + 4, 20		// version needed to extract: 2.0
	out.setUshort pos + 6, 2048		// flags: the name is in UTF-8
	out.setUshort pos + 8, rec.method
	out.setUshort pos + 10, rec.time
	out.setUshort pos + 12, rec.date
	out.setUint pos + 14, rec.crc
	out.setUint pos + 18, rec.body.len	// size as stored
	out.setUint pos + 22, rec.size		// size once extracted
	out.setUshort pos + 26, rec.name.len
	out.setUshort pos + 28, 0			// no "extra" field
	pos += 30
	if central then
		out.setUshort pos, 0			// no comment
		out.setUshort pos + 2, 0		// disk number
		out.setUshort pos + 4, 0		// internal attributes
		out.setUint pos + 6, rec.attributes
		out.setUint pos + 10, rec.offset	// where the local header is
		pos += 14
	end if
	out.copyFrom rec.name, 0, pos
	return pos + rec.name.len
end function

// pack: make a zip archive from a list of entries (see the top of this
// file).  Each file is compressed, unless that would not make it smaller.
// Returns the archive as a RawData.
pack = function(entries)
	recs = []
	total = 22	// (the end record)
	for e in entries
		rec = {}
		rec.name = _utf8(e.name)
		isFolder = e.name[-1] == "/"
		data = null
		if not isFolder and e.hasIndex("data") then data = e.data
		if data == null then data = new RawData
		date = null
		if e.hasIndex("date") then date = e.date
		td = _dosTimeAndDate(date)
		rec.time = td[0]
		rec.date = td[1]
		rec.size = data.len
		rec.method = STORED
		rec.body = data
		rec.crc = 0
		if data.len > 0 then
			rec.crc = _crc32(data)
			packed = _compress(data)
			if packed != null and packed.len < data.len then
				rec.method = DEFLATED
				rec.body = packed
			end if
		end if
		rec.attributes = 16 * isFolder	// (MS-DOS "directory" bit)
		total += 30 + 46 + rec.name.len * 2 + rec.body.len
		recs.push rec
	end for

	out = new RawData
	out.resize total
	pos = 0
	for rec in recs
		rec.offset = pos
		pos = _writeHeader(out, pos, rec, false)
		out.copyFrom rec.body, 0, pos
		pos += rec.body.len
	end for
	dirStart = pos
	for rec in recs
		pos = _writeHeader(out, pos, rec, true)
	end for
	out.setUint pos, END_SIG
	out.setUshort pos + 4, 0				// this disk's number
	out.setUshort pos + 6, 0				// disk where the directory starts
	out.setUshort pos + 8, recs.len			// entries on this disk
	out.setUshort pos + 10, recs.len		// entries in all
	out.setUint pos + 12, pos - dirStart	// size of the directory
	out.setUint pos + 16, dirStart			// where it starts
	out.setUshort pos + 20, 0				// no comment
	return out
end function

// unpack: read a zip archive (a RawData) into a list of entries (see the
// top of this file).  Every file is checked against its CRC-32.  Returns
// the list, or an error saying what is wrong.
unpack = function(zip)
	if not zip isa RawData then return err("not a RawData")
	// The end record is last, but may be followed by a comment of up to
	// 65535 bytes; so search backwards for its signature.
	pos = zip.len - 22
	stop = pos - 65535
	if stop < 0 then stop = 0
	while pos >= stop and zip.uint(pos) != END_SIG
		pos -= 1
	end while
	if pos < stop then return err("not a zip archive")
	count = zip.ushort(pos + 10)
	pos = zip.uint(pos + 16)	// (start of the directory)

	entries = []
	for i in range(1, count, 1)
		if pos + 46 > zip.len or zip.uint(pos) != CENTRAL_SIG then return err("damaged zip archive")
		flags = zip.ushort(pos + 8)
		method = zip.ushort(pos + 10)
		time = zip.ushort(pos + 12)
		date = zip.ushort(pos + 14)
		crc = zip.uint(pos + 16)
		storedSize = zip.uint(pos + 20)
		size = zip.uint(pos + 24)
		nameLen = zip.ushort(pos + 28)
		localPos = zip.uint(pos + 42)
		name = zip.utf8(pos + 46, nameLen)
		pos += 46 + nameLen + zip.ushort(pos + 30) + zip.ushort(pos + 32)

		entry = {"name": name, "date": _dateString(time, date)}
		entries.push entry
		if name == "" or name[-1] == "/" then continue	// (a folder)
		if flags % 2 then return err(name + ": encrypted, which is not supported")

		// The bytes follow the local header, which has its own name and
		// "extra" field (not always the same sizes as in the directory).
		start = localPos + 30 + zip.ushort(localPos + 26) + zip.ushort(localPos + 28)
		if start + storedSize > zip.len then return err(name + ": damaged")
		body = new RawData
		body.resize storedSize
		body.copyFrom zip, start, 0, storedSize
		if method == STORED or size == 0 then
			data = body
		else if method == DEFLATED then
			data = _decompress(body)
		else
			return err(name + ": unsupported compression method " + method)
		end if
		if data == null or data.len != size then return err(name + ": damaged")
		if size > 0 and _crc32(data) != crc then return err(name + ": damaged (bad CRC)")
		entry.data = data
	end for
	return entries
end function

// folderEntries: the entries for everything in a folder, and in the folders
// inside it, named relative to that folder.  Names starting with "." (like
// .DS_Store) are left out unless includeHidden is true.  Returns a list, or
// an error saying what went wrong.
folderEntries = function(path, includeHidden=false, prefix="")
	names = file.children(path)
	if names isa error then return err("can't read " + path, names)
	names.sort
	entries = []
	for name in names
		if name[0] == "." and not includeHidden then continue
		childPath = file.child(path, name)
		info = file.info(childPath)
		if info == null then continue
		if info.isDirectory then
			entries.push {"name": prefix + name + "/", "date": info.date}
			more = folderEntries(childPath, includeHidden, prefix + name + "/")
			if more isa error then return more
			entries += more
		else
			data = file.loadRaw(childPath)
			if data == null or data isa error then
				if info.size > 0 then return err("can't read " + childPath, data)
				data = new RawData	// (an empty file)
			end if
			entries.push {"name": prefix + name, "data": data, "date": info.date}
		end if
	end for
	return entries
end function

// packFolder: a zip archive of everything in a folder (see folderEntries).
// Returns a RawData, or an error saying what went wrong.
packFolder = function(path, includeHidden=false)
	entries = folderEntries(path, includeHidden)
	if entries isa error then return entries
	return pack(entries)
end function

// unpackToFolder: write the contents of a zip archive (a RawData, or a list
// of entries from unpack) into a folder, making folders as needed.
// Returns null on success, or an error saying what went wrong.
unpackToFolder = function(zip, path)
	entries = zip
	if zip isa RawData then entries = unpack(zip)
	if entries isa error then return entries
	if not file.exists(path) then
		result = file.makedir(path)
		if result != null then return result
	end if
	for e in entries
		parts = e.name.split("/")
		if parts.indexOf("..") != null then return err(e.name + ": unsafe name")
		dir = path
		for part in parts[:-1]
			if part == "" or part == "." then continue
			dir = file.child(dir, part)
			if not file.exists(dir) then
				result = file.makedir(dir)
				if result != null then return result
			end if
		end for
		if parts[-1] == "" then continue	// (a folder)
		filePath = file.child(dir, parts[-1])
		if e.data.len == 0 then
			f = file.open(filePath, "w")	// (an empty file: just create it)
			if f isa error then return f
			f.close
		else
			result = file.saveRaw(filePath, e.data)
			if result != null then return result
		end if
	end for
	return null
end function

runUnitTests = function
	print "Unit testing: zipUtil"
	errorCount = 0
	assertEqual = function(actual, expected, note)
		if @actual != @expected then
			print "Unit test failure (" + note + "): expected " + @expected + ", got " + @actual
			outer.errorCount += 1
		end if
	end function
	// Check that actual is an error whose message starts with expected.
	assertError = function(actual, expected, note)
		if not @actual isa error then
			print "Unit test failure (" + note + "): expected error """ + expected + """, got " + @actual
			outer.errorCount += 1
		else if actual.message[:expected.len] != expected then
			print "Unit test failure (" + note + "): expected error """ + expected + """, got """ + actual.message + """"
			outer.errorCount += 1
		end if
	end function

	bytes = function(s)
		return _utf8(s)
	end function

	assertEqual _dosTimeAndDate("2026-12-04 13:45:06"), [28067, 23940], "_dosTimeAndDate"
	assertEqual _dateString(28067, 23940), "2026-12-04 13:45:06", "_dateString"
	assertEqual _crc32(bytes("The quick brown fox jumps over the lazy dog")), 1095738169, "_crc32"

	text = "Hello, zip! " * 50
	entries = [
		{"name": "docs/", "date": "2025-01-02 03:04:06"},
		{"name": "docs/readme.txt", "data": bytes(text), "date": "2025-01-02 03:04:06"},
		{"name": "tiny.ms", "data": bytes("print 1")},
		{"name": "empty.txt", "data": new RawData},
		{"name": "caf" + char(233) + ".txt", "data": bytes("accents")}]
	zip = pack(entries)
	assertEqual zip.uint(0), LOCAL_SIG, "pack: starts with a local header"
	assertEqual zip.ushort(8), STORED, "pack: a folder is stored"

	back = unpack(zip)
	assertEqual back isa list, true, "unpack: returns a list"
	if back isa list then
		assertEqual back.len, 5, "unpack: count"
		assertEqual back[0].name, "docs/", "unpack: folder name"
		assertEqual back[0].hasIndex("data"), false, "unpack: folder has no data"
		assertEqual back[1].data.utf8, text, "unpack: compressed text"
		assertEqual back[1].date, "2025-01-02 03:04:06", "unpack: date"
		assertEqual back[2].data.utf8, "print 1", "unpack: stored text"
		assertEqual back[3].data.len, 0, "unpack: empty file"
		assertEqual back[4].name, "caf" + char(233) + ".txt", "unpack: UTF-8 name"
	end if

	// Damage a byte of the compressed file (just after its 30-byte header and
	// 15-byte name, which follow the 35 bytes of the docs/ folder's header).
	zip.setByte 85, 255 - zip.byte(85)
	assertError unpack(zip), "docs/readme.txt: damaged", "unpack: damaged data"
	assertError unpack(bytes("not a zip, just some text")), "not a zip archive", "unpack: not a zip"
	assertError unpack("hello"), "not a RawData", "unpack: not a RawData"

	if errorCount == 0 then
		print "All tests passed.  Zippy!"
	else
		print errorCount + " error" + "s" * (errorCount!=1) + " found."
	end if
end function

if globals == locals then runUnitTests
