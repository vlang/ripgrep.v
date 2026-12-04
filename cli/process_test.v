module cli

import io
import os

fn test_command_reader_streams_stdout() {
	$if windows {
		return
	}
	mut cmd := Command.new('sh')
	cmd.args(['-c', 'printf hello; sleep 0.05; printf world'])
	mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
	mut out := []u8{len: 16}
	nread := rdr.read(mut out) or { panic(err.msg()) }
	mut all := []u8{}
	all << out[..nread]
	for {
		mut buf := []u8{len: 16}
		n := rdr.read(mut buf) or {
			if err is io.Eof {
				break
			}
			panic(err.msg())
		}
		all << buf[..n]
	}
	assert all.bytestr() == 'helloworld'
}

fn test_command_reader_stdin_path_feeds_child() {
	path := os.join_path(os.temp_dir(), 'ripgrep_v_command_reader_stdin_${os.getpid()}.txt')
	os.write_file(path, 'preprocessor stdin\n') or { panic(err.msg()) }
	defer {
		os.rm(path) or {}
	}
	mut cmd := if os.user_os() == 'windows' { Command.new('more.com') } else { Command.new('cat') }
	cmd.stdin_path(path)
	mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
	mut all := []u8{}
	for {
		mut buf := []u8{len: 16}
		n := rdr.read(mut buf) or {
			if err is io.Eof {
				break
			}
			panic(err.msg())
		}
		all << buf[..n]
	}
	assert all.bytestr() == 'preprocessor stdin\n'
}

fn test_command_reader_error_includes_stderr() {
	$if windows {
		return
	}
	mut cmd := Command.new('sh')
	cmd.args(['-c', 'printf problem >&2; exit 7'])
	mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
	mut buf := []u8{len: 16}
	rdr.read(mut buf) or {
		assert err.msg().contains('problem')
		return
	}
	panic('expected command stderr error')
}

fn test_command_reader_close_drains_large_stderr() {
	$if windows {
		return
	}
	mut cmd := Command.new('sh')
	cmd.args(['-c', 'dd if=/dev/zero bs=1024 count=128 1>&2 2>/dev/null; exit 7'])
	mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
	rdr.close() or {
		assert err.msg().contains('---')
		return
	}
	panic('expected command stderr error')
}

fn test_command_reader_close_ignores_successful_stderr() {
	$if windows {
		return
	}
	mut cmd := Command.new('sh')
	cmd.args(['-c', 'dd if=/dev/zero bs=1024 count=128 1>&2 2>/dev/null; exit 0'])
	mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
	rdr.close() or { panic(err.msg()) }
}

fn test_command_reader_search_read_then_close_reports_stderr() {
	$if windows {
		return
	}
	os.find_abs_path_of_executable('gzip') or { return }
	path := os.join_path(os.temp_dir(), 'ripgrep_v_command_reader_bad_gzip_${os.getpid()}.gz')
	os.write_file(path, 'not gzip\n') or { panic(err.msg()) }
	defer {
		os.rm(path) or {}
	}
	mut cmd := Command.new('gzip')
	cmd.args(['-d', '-c', path])
	mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
	mut buf := []u8{len: 128}
	for {
		rdr.read_for_search(mut buf) or {
			if err is io.Eof {
				break
			}
			panic(err.msg())
		}
	}
	rdr.close() or {
		if !err.msg().contains('not in gzip format') {
			panic('unexpected gzip close error: ${err.msg()}')
		}
		return
	}
	panic('expected gzip stderr error')
}

fn test_command_reader_closed_with_error_reports_it_every_time() {
	// No child process, so this also runs on Windows.
	mut rdr := CommandReader{
		closed:      true
		close_error: 'problem'
	}
	mut messages := []string{}
	for _ in 0 .. 3 {
		mut message := 'no error'
		rdr.close() or { message = err.msg() }
		messages << message
	}
	assert messages == ['problem', 'problem', 'problem']
}

fn test_command_reader_closed_without_error_reports_nothing() {
	mut rdr := CommandReader{
		closed: true
	}
	for _ in 0 .. 3 {
		rdr.close() or { panic('close of a cleanly closed reader failed: ${err.msg()}') }
	}
}

fn test_command_reader_close_reports_remembered_error_every_time() {
	$if windows {
		return
	}
	mut cmd := Command.new('sh')
	cmd.args(['-c', 'printf problem >&2; exit 7'])
	mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
	mut buf := []u8{len: 16}
	for {
		rdr.read_for_search(mut buf) or {
			if err is io.Eof {
				break
			}
			panic(err.msg())
		}
	}
	mut messages := []string{}
	for _ in 0 .. 3 {
		mut message := 'no error'
		rdr.close() or { message = err.msg() }
		messages << message
	}
	for message in messages {
		assert message.contains('problem'), 'close results: ${messages}'
	}
}

fn test_command_reader_close_after_eof_reports_failure_with_empty_stderr() {
	$if windows {
		return
	}
	mut cmd := Command.new('sh')
	cmd.args(['-c', 'exit 7'])
	mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
	mut buf := []u8{len: 16}
	for {
		rdr.read_for_search(mut buf) or {
			if err is io.Eof {
				break
			}
			panic(err.msg())
		}
	}
	rdr.close() or {
		assert err.msg() == '<stderr is empty>'
		return
	}
	panic('expected an error for a failed command that wrote nothing to stderr')
}

fn open_fd_count() int {
	return (os.ls('/proc/self/fd') or { panic(err.msg()) }).len
}

fn test_command_reader_close_releases_child_pipes() {
	$if !linux {
		return
	}
	for script in ['exit 0', 'printf problem >&2; exit 7'] {
		before := open_fd_count()
		for _ in 0 .. 8 {
			mut cmd := Command.new('sh')
			cmd.args(['-c', script.clone()])
			mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
			mut buf := []u8{len: 16}
			for {
				rdr.read_for_search(mut buf) or { break }
			}
			rdr.close() or {}
		}
		assert open_fd_count() == before, 'descriptors left open after `${script}`'
	}
}

fn test_command_reader_search_read_pointer_then_close_reports_stderr() {
	$if windows {
		return
	}
	os.find_abs_path_of_executable('gzip') or { return }
	path := os.join_path(os.temp_dir(), 'ripgrep_v_command_reader_bad_gzip_ptr_${os.getpid()}.gz')
	os.write_file(path, 'not gzip\n') or { panic(err.msg()) }
	defer {
		os.rm(path) or {}
	}
	mut cmd := Command.new('gzip')
	cmd.args(['-d', '-c', path])
	mut rdr := CommandReader.new(cmd) or { panic(err.msg()) }
	mut rdr_ptr := &rdr
	mut buf := []u8{len: 128}
	for {
		rdr_ptr.read_for_search(mut buf) or {
			if err is io.Eof {
				break
			}
			panic(err.msg())
		}
	}
	rdr_ptr.close() or {
		if !err.msg().contains('not in gzip format') {
			panic('unexpected gzip close error: ${err.msg()}')
		}
		return
	}
	panic('expected gzip stderr error')
}
