# The Ruby call stack in the response to stackTrace (add_mruby_stack)

# mruby-debug with the call stack helpers, answering through DAP evaluate
class StackDAPClient < MockDAPClient
  FRAMES = [['Foo#bar', '/work/a.rb', '11'],
            ['Foo.baz', 'mrblib/array.rb', '21'],
            ['Array#each', '', '']].freeze

  attr_reader :expressions

  def evaluate(args)
    @expressions ||= []
    @expressions << args['expression']
    result = if args['expression'] == 'mrb_debug_get_frame_count(mrb)'
               FRAMES.size.to_s
             else
               frame = FRAMES[args['expression'].split(', ')[1].to_i]
               text = "[\"#{frame[0]}\",\"#{frame[1]}\",\"#{frame[2]}\"]"
               "0x000000011802b704 \"#{text.gsub('"') { '\\"' }}\""
             end
    yield({ 'success' => true, 'body' => { 'result' => result } })
  end
end

def stack_native_frames
  [{ 'id' => 524288, 'name' => 'mrb_debug_breakpoint_function', 'line' => 272,
     'source' => { 'path' => '/work/mrb_debug.c' } },
   { 'id' => 524289, 'name' => 'mrb_vm_exec', 'line' => 3718, 'source' => { 'path' => 'src/vm.c' } }]
end

def build_stack_proxy(arguments = { 'threadId' => 1 })
  proxy = build_mock_dap_proxy
  proxy.instance_variable_set(:@debugger, StackDAPClient.new)
  proxy.instance_variable_set(:@request_buffer,
                              [{ 'seq' => 9, 'command' => 'stackTrace', 'arguments' => arguments }])
  proxy
end

def stack_response(frames = stack_native_frames)
  { 'type' => 'response', 'command' => 'stackTrace', 'request_seq' => 9, 'success' => true,
    'body' => { 'stackFrames' => frames, 'totalFrames' => frames.size } }
end

def stack_names(response)
  response['body']['stackFrames'].map { |frame| frame['name'] }
end

assert('add_mruby_stack puts the Ruby frames before the native ones, which become subtle') do
  response = build_stack_proxy.add_mruby_stack(stack_response)
  frames = response['body']['stackFrames']

  assert_equal ['Foo#bar', 'Foo.baz', 'Array#each', 'mrb_debug_breakpoint_function', 'mrb_vm_exec'],
               stack_names(response)
  assert_equal 5, response['body']['totalFrames']
  assert_equal [524287, 524286, 524285, 524288, 524289], frames.map { |frame| frame['id'] }
  assert_equal '/foo/bar/baz', frames[0]['source']['path']
  assert_equal 11, frames[0]['line']
  assert_equal 'mrblib/array.rb', frames[1]['source']['path']
  assert_equal 21, frames[1]['line']
  assert_nil frames[2]['source']
  assert_equal 0, frames[2]['line']
  assert_nil frames[0]['presentationHint']
  assert_equal 'subtle', frames[3]['presentationHint']
end

assert('add_mruby_stack cuts the range that was asked for and reads only those frames') do
  proxy = build_stack_proxy({ 'threadId' => 1, 'levels' => 1 })
  response = proxy.add_mruby_stack(stack_response)

  assert_equal ['Foo#bar'], stack_names(response)
  assert_equal 5, response['body']['totalFrames']
  assert_equal [524286, 524285], proxy.instance_variable_get(:@mruby_caller_ids)
  assert_equal ['mrb_debug_get_frame_count(mrb)', 'mrb_debug_get_frame(mrb, 0)'],
               proxy.instance_variable_get(:@debugger).expressions

  proxy = build_stack_proxy({ 'threadId' => 1, 'startFrame' => 2, 'levels' => 2 })
  response = proxy.add_mruby_stack(stack_response)

  assert_equal ['Array#each', 'mrb_debug_breakpoint_function'], stack_names(response)
  assert_equal 524287, proxy.instance_variable_get(:@last_stack)['id']
end

assert('add_mruby_stack only cuts the range of a stack that is not at a Ruby line') do
  frames = [{ 'id' => 524288, 'name' => 'user_func' }, { 'id' => 524289, 'name' => 'main' }]
  proxy = build_stack_proxy({ 'threadId' => 1, 'levels' => 1 })
  response = proxy.add_mruby_stack(stack_response(frames))

  assert_equal ['user_func'], stack_names(response)
  assert_nil response['body']['stackFrames'][0]['presentationHint']
  assert_equal 2, response['body']['totalFrames']
end

assert('mruby_stack_trace asks the adapter for the whole stack and keeps the request') do
  proxy = build_mock_dap_proxy
  proxy.instance_variable_set(:@mruby_code_fetch_bp, true)
  request = { 'seq' => 9, 'command' => 'stackTrace',
              'arguments' => { 'threadId' => 1, 'startFrame' => 2, 'levels' => 3 } }

  forwarded = proxy.mruby_stack_trace(request)

  assert_equal({ 'threadId' => 1 }, forwarded['arguments'])
  assert_equal 3, request['arguments']['levels']
end

assert('mruby_variables leaves the references of the native adapter alone') do
  proxy = build_mock_dap_proxy
  proxy.instance_variable_set(:@last_stack, { 'id' => 524287, 'source' => { 'path' => '/work/a.rb' } })
  request = { 'seq' => 4, 'command' => 'variables', 'arguments' => { 'variablesReference' => 1 } }

  assert_equal request, proxy.mruby_variables(request)
end

assert('mruby_scopes says that a caller frame has no variables yet') do
  reader, writer = IO.pipe
  proxy = build_mock_dap_proxy
  proxy.instance_variable_set(:@mruby_code_fetch_bp, true)
  proxy.instance_variable_set(:@client_out, writer)
  proxy.instance_variable_set(:@last_stack, { 'id' => 524287, 'source' => { 'path' => '/work/a.rb' } })
  proxy.instance_variable_set(:@mruby_caller_ids, [524286])
  request = { 'seq' => 4, 'command' => 'scopes', 'arguments' => { 'frameId' => 524286 } }

  assert_nil proxy.mruby_scopes(request)
  assert_include reader.sysread(4096), 'variables of caller frames are not available yet'
ensure
  reader.close unless reader.nil? || reader.closed?
  writer.close unless writer.nil? || writer.closed?
end
