// Image Disk maker.
//
// An "image disk" is a Mini Micro disk hidden inside a picture.  It looks
// like an ordinary picture of a floppy disk -- but mount it in a disk slot,
// and there are your files!  That makes it easy to share a game: post the
// picture, and anyone with Mini Micro can mount it and play.
//
// How does it work?  Each pixel has four color channels (red, green, blue
// and alpha), each a number from 0 to 255.  If we change only the lowest two
// bits of each one, the number changes by at most 3 -- too little for anyone
// to see.  But 2 bits x 4 channels = 8 bits, which is one byte per pixel.
// So a 256x256 picture can carry 65536 bytes.
//
// The bytes we hide are a zip archive of the disk's files (see
// /sys/lib/zipUtil.ms), after a 12-byte header: the letters "MiniDisk",
// then the size of the zip in 4 bytes, most significant first.  They go one
// per pixel, starting at the top-left and reading across each row, like
// text on a page.  Within each byte, the top two bits go in the alpha
// channel, then red, then green, and the lowest two bits in blue.
//
// Note: many web sites shrink or re-compress pictures you post, which
// destroys the hidden data.  Share image disks somewhere that keeps the
// original PNG file.

import "zipUtil"

CAPACITY = 256 * 256 - 12	// bytes of zip that fit in a 256x256 picture
LABEL_IMAGE = "/sys/pics/BlankDiskWithLabel.png"
IMAGE_X = 660; IMAGE_Y = 50   // position of disk preview on screen

// The white label area on that picture, and the fonts we can print with
// (each with its character width and line height, in pixels).
labelArea = {"left": 25, "right": 230, "bottom": 106, "top": 244}
fonts = [
	{"name": "large", "width": 20, "height": 32},
	{"name": "normal", "width": 14, "height": 24},
	{"name": "medium", "width": 11, "height": 19},
	{"name": "small", "width": 8, "height": 14}]

// Pixel number i, counting from the top-left and across each row, is at
// this x and y.  (In Mini Micro, y counts up from the bottom.)
pixelXY = function(image, i)
	return [i % image.width, image.height - 1 - floor(i / image.width)]
end function

// Hide one byte in a color: put its bits into the lowest two bits of each
// channel.  Both the color and the result are [r, g, b, a] lists.
hideByte = function(c, byte)
	a = floor(byte / 64)
	r = floor(byte / 16) % 4
	g = floor(byte / 4) % 4
	b = byte % 4
	return [c[0] - c[0] % 4 + r, c[1] - c[1] % 4 + g,
	        c[2] - c[2] % 4 + b, c[3] - c[3] % 4 + a]
end function

// Get back the byte hidden in a color (an [r, g, b, a] list).
foundByte = function(c)
	return (c[3] % 4) * 64 + (c[0] % 4) * 16 + (c[1] % 4) * 4 + c[2] % 4
end function

// encode: hide a zip archive (a RawData) in a picture (an Image), which is
// changed in place.  Returns null, or an error saying what went wrong.
encode = function(zip, image)
	if 12 + zip.len > image.width * image.height then
		return err("too big: " + zip.len + " bytes, but the limit is " + CAPACITY)
	end if
	// Put the header and the zip together, in one RawData.
	data = new RawData
	data.resize 12 + zip.len
	data.setUtf8 0, "MiniDisk"
	data.littleEndian = false	// (the size is stored most significant byte first)
	data.setUint 8, zip.len
	data.copyFrom zip, 0, 12
	// Then hide it, one byte per pixel.
	for i in range(0, data.len - 1)
		xy = pixelXY(image, i)
		c = color.toList(image.pixel(xy[0], xy[1]))
		image.setPixel xy[0], xy[1], color.fromList(hideByte(c, data.byte(i)))
	end for
	return null
end function

// Get back the byte hidden in pixel number i of a picture.
readByte = function(image, i)
	xy = pixelXY(image, i)
	return foundByte(color.toList(image.pixel(xy[0], xy[1])))
end function

// decode: find the zip archive hidden in a picture.
// Returns it as a RawData, or null if the picture is not an image disk.
decode = function(image)
	if image == null or image.width * image.height < 12 then return null
	tag = ""
	for i in range(0, 7)
		tag += char(readByte(image, i))
	end for
	if tag != "MiniDisk" then return null
	size = 0
	for i in range(8, 11)
		size = size * 256 + readByte(image, i)
	end for
	if size < 1 or 12 + size > image.width * image.height then return null
	zip = new RawData
	zip.resize size
	for i in range(0, size - 1)
		zip.setByte i, readByte(image, 12 + i)
	end for
	return zip
end function

// makeLabel: draw the blank disk picture, print the given lines of text
// centered on its label, and return the result as a new Image.  This draws
// on gfx, at the bottom-left of the screen.
makeLabel = function(lines)
	// Use the biggest font in which every line fits.
	width = labelArea.right - labelArea.left
	height = labelArea.top - labelArea.bottom
	longest = 0
	for line in lines
		if line.len > longest then longest = line.len
	end for
	for font in fonts
		if longest * font.width <= width and lines.len * font.height <= height then break
	end for

	gfx.clear
	gfx.drawImage file.loadImage(LABEL_IMAGE), IMAGE_X, IMAGE_Y
	midX = IMAGE_X + (labelArea.left + labelArea.right) / 2
	midY = IMAGE_Y + (labelArea.bottom + labelArea.top) / 2
	y = midY + lines.len * font.height / 2	// (top of the first line)
	for line in lines
		y -= font.height
		x = midX - line.len * font.width / 2
		gfx.print line, round(x), round(y), color.black, font.name
	end for
	return gfx.getImage(IMAGE_X, IMAGE_Y, 256, 256)
end function

// burn: make an image disk of everything in a folder, with the given lines
// of label text, and save it as a PNG file.  Returns null, or a string
// saying what went wrong.
burn = function(folder, pngPath, labelLines)
	zip = zipUtil.packFolder(folder)
	if zip isa error then return zip
	image = makeLabel(labelLines)
	result = encode(zip, image)
	if result != null then return result
	return file.saveImage(pngPath, image)
end function

// extract: write the files of an image disk into a folder.
// Returns null, or an error saying what went wrong.
extract = function(pngPath, folder)
	image = file.loadImage(pngPath)
	if image == null or image isa error then return err("can't load " + pngPath, image)
	zip = decode(image)
	if zip == null then return err(pngPath + " is not an image disk")
	return zipUtil.unpackToFolder(zip, folder)
end function

//----------------------------------------------------------------------
// The program itself: ask what to do, and do it.
//----------------------------------------------------------------------

// Ask a question; an empty answer gives the default (if there is one).
ask = function(prompt, default="")
	if default then prompt += " [" + default + "]"
	answer = input(prompt + ": ")
	if answer == "" then return default else return answer
end function

doBurn = function
	folder = ask("Folder to put on the disk", file.curdir)
	if not file.exists(folder) then
		print "No such folder: " + folder
		return
	end if
	zip = zipUtil.packFolder(folder)
	if zip isa error then
		print zip.message
		return
	end if
	print "Zipped, that comes to " + zip.len + " bytes (the limit is " + CAPACITY + ")."
	if zip.len > CAPACITY then
		print "Sorry, that's too big for an image disk."
		return
	end if

	print "Type the label, one line at a time.  An empty line ends it."
	lines = []
	while lines.len < 5
		line = input("Label line " + (lines.len + 1) + ": ")
		if line == "" then break
		lines.push line
	end while
	globals.image = makeLabel(lines)

	name = file.name(folder)
	if name == "" or name == "/" then name = "disk"
	pngPath = ask("Save it as", file.child(file.curdir, name + ".png"))
	if pngPath[-4:].lower != ".png" then pngPath += ".png"
	print "Hiding the data in the picture..."
	result = encode(zip, image)
	if result == null then result = file.saveImage(pngPath, image)
	if result != null then
		print result.message
		return
	end if
	// Check our work: read it back, and let unpack test every file's CRC.
	check = zipUtil.unpack(decode(file.loadImage(pngPath)))
	if check isa error then
		print "The saved disk doesn't read back correctly: " + check.message
		return
	end if
	gfx.fillRect IMAGE_X, IMAGE_Y, 256, 256, color.clear
	gfx.drawImage image, IMAGE_X, IMAGE_Y
	print "Saved " + pngPath + ","
	print "containing " + check.len + " files and folders."
end function

doExtract = function
	pngPath = ask("Image disk to read")
	if pngPath == "" then return
	folder = ask("Folder to put its files in", pngPath[:-4])
	result = extract(pngPath, folder)
	if result != null then
		print result.message
	else
		print "Done; the files are in " + folder
	end if
end function

main = function
	clear
	print "Image Disk Utility"
	print
	print "An image disk is a Mini Micro disk hidden inside a 256x256 picture."
	print
	print "1. Make an image disk from a folder"
	print "2. Get the files back out of an image disk"
	choice = val(input("Your choice (1 or 2): "))
	if choice == 1 then
		doBurn
	else if choice == 2 then
		doExtract
	end if
end function

if globals == locals then main
