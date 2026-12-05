##
## DapProxy Test
##
class DapProxy
  attr_accessor :request_buffer, :mruby_code_fetch_source, :mruby_code_fetch_line
end

assert('initialize') do
  proxy = build_mock_dap_proxy
  assert_equal 0, proxy.mruby_code_fetch_line
end

assert('restore_response') do
  proxy = build_mock_dap_proxy
  proxy.request_buffer = [{ 'seq' => 1, 'command' => 'next' }, { 'seq' => 3, 'command' => 'stepIn' },
                          { 'command' => 'next', 'arguments' => { 'threadId' => 38 },
                            'type' => 'request', 'seq' => 152 }]
  ret = proxy.restore_response({ 'body' => { 'allThreadsContinued' => true },
                                 'command' => 'continue', 'request_seq' => 152, 'seq' => 0,
                                 'success' => true, 'type' => 'response' })
  assert_equal 'next', ret['command']
end

assert('add_mruby_stack levels == 1') do
  proxy = build_mock_dap_proxy
  proxy.request_buffer = [{ 'seq' => 1, 'command' => 'next' }, { 'seq' => 3, 'command' => 'stepIn' },
                          { 'command' => 'next', 'arguments' => { 'threadId' => 38 },
                            'type' => 'request', 'seq' => 152 },
                          { 'command' => 'stackTrace',
                            'arguments' => { 'threadId' => 871, 'startFrame' => 0, 'levels' => 1 },
                            'type' => 'request', 'seq' => 9 }]
  ret = proxy.add_mruby_stack({ 'body' => {
                                  'stackFrames' => [{ 'column' => 22, 'id' => 288, 'line' => 100,
                                                      'name' => 'mrb_debug_breakpoint_function',
                                                      'source' => { 'name' => 'mruby_gdb.c',
                                                       'path' => '/home/mruby-gdb/src/mruby_gdb.c' } }],
                                   'totalFrames' => 11 },
                                'command' => 'stackTrace', 'request_seq' => 9, 'seq' => 0,
                                'success' => true, 'type' => 'response' })
  assert_kind_of Hash, ret
  assert_equal 1, ret['body']['stackFrames'].size
  assert_equal '/foo/bar/baz', ret['body']['stackFrames'][0]['source']['path']
  assert_equal 12, ret['body']['totalFrames']
end

class PollingDAPClient
  attr_accessor :message, :on_pending, :on_timeout

  def poll_message
    @message
  end
end

assert('process_adapter does nothing while a message is still arriving') do
  proxy = build_mock_dap_proxy
  client = PollingDAPClient.new
  proxy.instance_variable_set(:@debugger, client)
  reader, writer = IO.pipe
  proxy.instance_variable_set(:@client_out, writer)

  proxy.process_adapter

  assert_nil IO.select([reader], nil, nil, 0)
ensure
  reader.close unless reader.nil? || reader.closed?
  writer.close unless writer.nil? || writer.closed?
end

assert('handle_adapter_message forwards an event to the client') do
  proxy = build_mock_dap_proxy
  proxy.instance_variable_set(:@debugger, PollingDAPClient.new)
  reader, writer = IO.pipe
  proxy.instance_variable_set(:@client_out, writer)
  event = { 'seq' => 5, 'type' => 'event', 'event' => 'output', 'body' => { 'output' => 'hi' } }

  proxy.handle_adapter_message(event)

  _headers, forwarded = proxy.recv_message(reader)
  assert_equal event, forwarded
ensure
  reader.close unless reader.nil? || reader.closed?
  writer.close unless writer.nil? || writer.closed?
end

assert('process_adapter forwards the message that has arrived') do
  proxy = build_mock_dap_proxy
  client = PollingDAPClient.new
  client.message = { 'seq' => 6, 'type' => 'event', 'event' => 'continued', 'body' => {} }
  proxy.instance_variable_set(:@debugger, client)
  reader, writer = IO.pipe
  proxy.instance_variable_set(:@client_out, writer)

  proxy.process_adapter

  _headers, forwarded = proxy.recv_message(reader)
  assert_equal 'continued', forwarded['event']
ensure
  reader.close unless reader.nil? || reader.closed?
  writer.close unless writer.nil? || writer.closed?
end

class DapProxyForDisconnectTest < DapProxy
  attr_reader :shutdown_count

  def shutdown_adapter
    @shutdown_count = (@shutdown_count || 0) + 1
  end
end

def build_disconnect_test_proxy(writer)
  proxy = DapProxyForDisconnectTest.allocate
  proxy.instance_variable_set(:@debugger, PollingDAPClient.new)
  proxy.instance_variable_set(:@debugger_config, DapProxy::DEFAULT_DEBUGGER_CONFIG.dup)
  proxy.instance_variable_set(:@logger, $stderr)
  proxy.instance_variable_set(:@mruby_code_fetch_bp, nil)
  proxy.instance_variable_set(:@request_buffer, [])
  proxy.instance_variable_set(:@client_out, writer)
  proxy
end

assert('disconnect_response? recognizes the response to a disconnect request') do
  proxy = build_mock_dap_proxy

  assert_true proxy.disconnect_response?({ 'type' => 'response', 'command' => 'disconnect', 'success' => true })
  assert_false proxy.disconnect_response?({ 'type' => 'response', 'command' => 'next' })
  assert_false proxy.disconnect_response?({ 'type' => 'event', 'event' => 'terminated' })
  assert_false proxy.disconnect_response?({ 'type' => 'request', 'command' => 'disconnect' })
end

assert('handle_adapter_message forwards the disconnect response and then shuts the adapter down') do
  reader, writer = IO.pipe
  proxy = build_disconnect_test_proxy(writer)
  response = { 'seq' => 9, 'type' => 'response', 'request_seq' => 4, 'command' => 'disconnect', 'success' => true }

  proxy.handle_adapter_message(response)

  _headers, forwarded = proxy.recv_message(reader)
  assert_equal response, forwarded
  assert_equal 1, proxy.shutdown_count
ensure
  reader.close unless reader.nil? || reader.closed?
  writer.close unless writer.nil? || writer.closed?
end

assert('handle_adapter_message keeps the adapter for other responses') do
  reader, writer = IO.pipe
  proxy = build_disconnect_test_proxy(writer)

  proxy.handle_adapter_message({ 'seq' => 9, 'type' => 'response', 'request_seq' => 4, 'command' => 'next', 'success' => true })

  assert_nil proxy.shutdown_count
ensure
  reader.close unless reader.nil? || reader.closed?
  writer.close unless writer.nil? || writer.closed?
end

# Ruby breakpoints of several files: the request to the adapter holds all of them, the response to
# the client only those of the file it asked for.
def build_breakpoint_proxy
  proxy = build_mock_dap_proxy
  proxy.instance_variable_set(:@mruby_code_fetch_bp,
                              MrubyBreakpoint.new('/m/mrb_debug.c', 269, 'mrb_debug_breakpoint_function'))
  proxy.instance_variable_set(:@ruby_breakpoint_requests, {})
  proxy
end

# As process_client does: keep the client's request, then rewrite it.
def send_ruby_breakpoints(proxy, seq, path, lines)
  message = { 'seq' => seq, 'type' => 'request', 'command' => 'setBreakpoints',
              'arguments' => { 'source' => { 'path' => path, 'name' => File.basename(path) },
                               'breakpoints' => lines.map { |l| { 'line' => l } } } }
  proxy.request_buffer.push message.dup
  proxy.breakpoints_r2c(message)
end

# The adapter's answer: the one native breakpoint of the Ruby breakpoints (c_breakpoints_line).
def native_breakpoints_response(seq)
  { 'type' => 'response', 'command' => 'setBreakpoints', 'request_seq' => seq, 'seq' => 0,
    'success' => true,
    'body' => { 'breakpoints' => [{ 'id' => 2, 'line' => 272, 'verified' => true,
                                    'source' => { 'name' => 'mrb_debug.c', 'path' => '/m/mrb_debug.c' } }] } }
end

assert('breakpoints_c2r returns the breakpoints of the second file only') do
  proxy = build_breakpoint_proxy
  send_ruby_breakpoints(proxy, 3, '/w/a.rb', [2])
  ret = proxy.breakpoints_c2r(native_breakpoints_response(3))
  assert_equal 1, ret['body']['breakpoints'].size
  assert_equal '/w/a.rb', ret['body']['breakpoints'][0]['source']['path']
  assert_equal 2, ret['body']['breakpoints'][0]['line']

  sent = send_ruby_breakpoints(proxy, 5, '/w/b.rb', [3, 7])
  assert_equal 1, sent['arguments']['breakpoints'].size
  assert_equal 3, sent['arguments']['breakpoints'][0]['condition'].split(' || ').size
  ret = proxy.breakpoints_c2r(native_breakpoints_response(5))
  bps = ret['body']['breakpoints']
  assert_equal 2, bps.size
  assert_equal ['/w/b.rb', '/w/b.rb'], bps.map { |bp| bp['source']['path'] }
  assert_equal [3, 7], bps.map { |bp| bp['line'] }
  assert_equal [2, 2], bps.map { |bp| bp['id'] }
  assert_equal [true, true], bps.map { |bp| bp['verified'] }
end

assert('breakpoints_c2r returns no breakpoint when a file has none left') do
  proxy = build_breakpoint_proxy
  send_ruby_breakpoints(proxy, 3, '/w/a.rb', [2])
  send_ruby_breakpoints(proxy, 5, '/w/b.rb', [3])
  send_ruby_breakpoints(proxy, 7, '/w/a.rb', [])
  ret = proxy.breakpoints_c2r(native_breakpoints_response(7))
  assert_equal [], ret['body']['breakpoints']
end

assert('breakpoints_c2r passes on a response whose request was not rewritten') do
  proxy = build_breakpoint_proxy
  send_ruby_breakpoints(proxy, 3, '/w/a.rb', [2])
  proxy.request_buffer.push({ 'seq' => 4, 'type' => 'request', 'command' => 'setFunctionBreakpoints',
                              'arguments' => { 'breakpoints' => [{ 'name' => 'foo' }] } })
  response = native_breakpoints_response(4)
  response['command'] = 'setFunctionBreakpoints'
  ret = proxy.breakpoints_c2r(response)
  assert_equal 'mrb_debug.c', ret['body']['breakpoints'][0]['source']['name']
  assert_equal 272, ret['body']['breakpoints'][0]['line']
end

assert('breakpoints_c2r passes on a failed response') do
  proxy = build_breakpoint_proxy
  send_ruby_breakpoints(proxy, 3, '/w/a.rb', [2])
  response = { 'type' => 'response', 'command' => 'setBreakpoints', 'request_seq' => 3, 'seq' => 0,
               'success' => false, 'message' => 'failed' }
  assert_equal response, proxy.breakpoints_c2r(response)
end

# Answers setFunctionBreakpoints with the location of the hook and keeps the names it was sent.
class FunctionBreakpointDAPClient
  attr_reader :sent_names

  def initialize
    @sent_names = []
  end

  def setFunctionBreakpoints(args)
    names = args['breakpoints'].map { |bp| bp.is_a?(Hash) ? bp['name'] : bp.to_h['name'] }
    @sent_names.push names
    located = names.map { { 'verified' => true, 'line' => 269, 'source' => { 'path' => '/m/mrb_debug.c' } } }
    yield({ 'success' => true, 'body' => { 'breakpoints' => located } })
  end
end

def build_function_breakpoint_proxy
  proxy = build_mock_dap_proxy
  proxy.instance_variable_set(:@debugger, FunctionBreakpointDAPClient.new)
  proxy.instance_variable_set(:@ruby_breakpoint_requests, {})
  proxy
end

assert('the first Ruby breakpoint keeps the function breakpoints of the client') do
  proxy = build_function_breakpoint_proxy
  proxy.mruby_set_function_breakpoints({ 'seq' => 3, 'type' => 'request', 'command' => 'setFunctionBreakpoints',
                                         'arguments' => { 'breakpoints' => [{ 'name' => 'foo' },
                                                                            { 'name' => 'bar' }] } })
  send_ruby_breakpoints(proxy, 5, '/w/a.rb', [2])

  hook = 'mrb_debug_breakpoint_function'
  assert_equal [[hook, 'foo', 'bar'], %w[foo bar]], proxy.instance_variable_get(:@debugger).sent_names
  assert_equal 269, proxy.mruby_code_fetch_line
end

assert('the first Ruby breakpoint without function breakpoints of the client') do
  proxy = build_function_breakpoint_proxy
  send_ruby_breakpoints(proxy, 5, '/w/a.rb', [2])

  assert_equal [['mrb_debug_breakpoint_function'], []], proxy.instance_variable_get(:@debugger).sent_names
end

assert('the proxy can exit: Kernel#exit comes from the mruby-exit gem') do
  assert_true Object.new.respond_to?(:exit, true)
end
