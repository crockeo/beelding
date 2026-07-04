develop:
	watchexec --clear --exts=zig --restart --watch=. -- zig build run

todo:
	rg 'panic\("TODO"\)'
