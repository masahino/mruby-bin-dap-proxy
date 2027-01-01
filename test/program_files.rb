# Ruby breakpoints in files the program was not built from (program_has_file?)

PROGRAM_FILES_PATH = '/tmp/mruby_dap_proxy_program_files_test'.freeze

# A stand-in for a program built with enable_debug from /w/a.rb only
def with_program
  File.open(PROGRAM_FILES_PATH, 'wb') { |f| f.write "\0\1code\0/w/a.rb\0more\xff\0" }
  yield build_mock_dap_proxy
ensure
  File.delete(PROGRAM_FILES_PATH) if File.exist?(PROGRAM_FILES_PATH)
end

# The answer the client gets to a breakpoint on line 5 of a file
def ruby_breakpoint_answer(proxy, path)
  proxy.instance_variable_set(:@mruby_code_fetch_bp,
                              MrubyBreakpoint.new('/m/mrb_debug.c', 269, 'mrb_debug_breakpoint_function'))
  proxy.instance_variable_set(:@ruby_breakpoint_requests, {})
  message = { 'seq' => 3, 'type' => 'request', 'command' => 'setBreakpoints',
              'arguments' => { 'source' => { 'path' => path }, 'breakpoints' => [{ 'line' => 5 }] } }
  proxy.instance_variable_get(:@request_buffer).push message.dup
  proxy.breakpoints_r2c(message)
  ret = proxy.breakpoints_c2r({ 'type' => 'response', 'command' => 'setBreakpoints', 'request_seq' => 3,
                                'seq' => 0, 'success' => true,
                                'body' => { 'breakpoints' => [{ 'id' => 2, 'line' => 272, 'verified' => true }] } })
  ret['body']['breakpoints'][0]
end

assert('program_has_file? tells whether the program was built from a Ruby file') do
  with_program do |proxy|
    proxy.remember_program({ 'program' => PROGRAM_FILES_PATH })
    assert_true proxy.program_has_file?('/w/a.rb')
    assert_false proxy.program_has_file?('/w/b.rb')
  end
end

assert('program_has_file? is nil when the program is not known, cannot be read or runs a script') do
  with_program do |proxy|
    proxy.remember_program({ 'pid' => 1 })
    assert_nil proxy.program_has_file?('/w/b.rb')
    proxy.remember_program({ 'program' => '/tmp/no_such_dir/program' })
    assert_nil proxy.program_has_file?('/w/b.rb')
    proxy.remember_program({ 'program' => PROGRAM_FILES_PATH, 'args' => ['-d', 'b.rb'] })
    assert_nil proxy.program_has_file?('/w/b.rb')
  end
end

assert('the client is told that a breakpoint is in a file the program was not built from') do
  with_program do |proxy|
    proxy.remember_program({ 'program' => PROGRAM_FILES_PATH, 'args' => ['x'] })
    answer = ruby_breakpoint_answer(proxy, '/w/b.rb')
    assert_false answer['verified']
    assert_equal 'not built into mruby_dap_proxy_program_files_test, or built without enable_debug',
                 answer['message']
    assert_equal 5, answer['line']
    assert_equal '/w/b.rb', answer['source']['path']
  end
end

assert('the answer stays verified for a file of the program and when the program is not known') do
  with_program do |proxy|
    proxy.remember_program({ 'program' => PROGRAM_FILES_PATH })
    answer = ruby_breakpoint_answer(proxy, '/w/a.rb')
    assert_true answer['verified']
    assert_false answer.key?('message')
  end
  assert_true ruby_breakpoint_answer(build_mock_dap_proxy, '/w/b.rb')['verified']
end
