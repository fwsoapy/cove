tell application "Finder"
	tell disk "Cove"
		open
		delay 1
		set w to container window
		set current view of w to icon view
		set toolbar visible of w to false
		set statusbar visible of w to false
		set bounds of w to {200, 160, 840, 628}
		set o to icon view options of w
		set arrangement of o to not arranged
		set icon size of o to 112
		set text size of o to 13
		set background picture of o to file ".background:background.png"
		set position of item "Cove.app" to {170, 185}
		set position of item "Applications" to {470, 185}
		set position of item "README.txt" to {320, 345}
		update without registering applications
		delay 3
		close
	end tell
	delay 2
end tell
