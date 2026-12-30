# Breakpoints on lines without code (src/code_lines.c and move_to_code_lines)

def with_ruby_file(text)
  path = '/tmp/mruby_dap_proxy_code_lines_test.rb'
  File.open(path, 'w') { |f| f.write text }
  yield path
ensure
  File.delete(path) if File.exist?(path)
end

# 1: def, 3: blank, 5: end, 7: comment, 8: block, 11: comment
CODE_LINES_TEXT = "def a(x)\n  y = x + 1\n\n  y * 2\nend\n\n# about the block\n[1].each do |i|\n  a(i)\nend\n# last\n".freeze

def moved_lines(path, lines)
  breakpoints = lines.map { |line| { 'line' => line } }
  build_mock_dap_proxy.move_to_code_lines(path, breakpoints)
  breakpoints.map { |bp| bp['line'] }
end

assert('DapProxy.code_lines gives the lines with code, also those in methods and blocks') do
  with_ruby_file(CODE_LINES_TEXT) do |path|
    assert_equal [1, 2, 4, 8, 9], DapProxy.code_lines(path).uniq.sort
  end
end

assert('DapProxy.code_lines is nil for a file that cannot be read or compiled') do
  assert_nil DapProxy.code_lines('/tmp/no_such_dir/a.rb')
  with_ruby_file("def a(\n") { |path| assert_nil DapProxy.code_lines(path) }
end

assert('move_to_code_lines moves a breakpoint to the next line that has code') do
  with_ruby_file(CODE_LINES_TEXT) do |path|
    assert_equal [4, 4, 8, 1], moved_lines(path, [3, 4, 7, 1])
  end
end

assert('move_to_code_lines keeps the line when no code follows') do
  with_ruby_file(CODE_LINES_TEXT) { |path| assert_equal [11], moved_lines(path, [11]) }
end

assert('move_to_code_lines keeps the line when the file cannot be read or compiled') do
  assert_equal [3], moved_lines('/tmp/no_such_dir/a.rb', [3])
  with_ruby_file("def a(\n") { |path| assert_equal [1], moved_lines(path, [1]) }
end

assert('the client is told the line a breakpoint was moved to') do
  with_ruby_file(CODE_LINES_TEXT) do |path|
    proxy = build_mock_dap_proxy
    proxy.instance_variable_set(:@mruby_code_fetch_bp,
                                MrubyBreakpoint.new('/m/mrb_debug.c', 269, 'mrb_debug_breakpoint_function'))
    proxy.instance_variable_set(:@ruby_breakpoint_requests, {})
    message = { 'seq' => 3, 'type' => 'request', 'command' => 'setBreakpoints',
                'arguments' => { 'source' => { 'path' => path }, 'breakpoints' => [{ 'line' => 3 }] } }
    proxy.instance_variable_get(:@request_buffer).push message.dup

    sent = proxy.breakpoints_r2c(message)
    assert_include sent['arguments']['breakpoints'][0]['condition'], 'line==4 '

    ret = proxy.breakpoints_c2r({ 'type' => 'response', 'command' => 'setBreakpoints', 'request_seq' => 3,
                                  'seq' => 0, 'success' => true,
                                  'body' => { 'breakpoints' => [{ 'id' => 2, 'line' => 272 }] } })
    assert_equal [4], ret['body']['breakpoints'].map { |bp| bp['line'] }
  end
end
