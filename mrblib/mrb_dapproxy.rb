# DAP proxy
class DapProxy
  MRUBY_CODE_FETCH_FUNC = 'mrb_debug_breakpoint_function'.freeze
  MRUBY_CFUNC_FUNC = 'mrb_debug_cfunc_function'.freeze
  MRUBY_STEP_IN_PATTERN = '^mrb_debug_(breakpoint|cfunc)_function$'.freeze
  MRUBY_VARIABLE_TYPE = %w[local global instance].freeze
  # variablesReference of the scopes the proxy makes up: base + 1 ... so that they cannot be taken
  # for references of the native adapter (its variables are looked at with a native frame selected)
  MRUBY_VARIABLES_REFERENCE_BASE = 0x20000000

  DEFAULT_CONFIG = {
    adapter: 'lldb-vscode',
    adapter_type: 'lldb-vscode',
    adapter_port: nil,
    client_port: nil,
    mrb_debug_path: nil,
    mrb_debug_line: nil,
    logilfe: nil
  }
  DEFAULT_DEBUGGER_CONFIG = {
    variable_references: 2, # variableReferences for global variables
    condition_prefix: '',
    expression_prefix: '`',
    watch_evaluate: true # evaluate mruby helpers by DAP evaluate (not the command interpreter)
  }

  def initialize(config = DEFAULT_CONFIG)
    setup_logfile(config)
    setup_debugger(config)
    @readings = [@debugger.io]
    setup_client_io(config[:port])
    setup_mruby_breakpoint(config)
    @last_filename = ''
    @last_line = ''
    @last_ciidx = 999
    @last_stack = nil
    @request_buffer = []
    @ruby_breakpoint_requests = {} # seq of the setBreakpoints requests breakpoints_r2c rewrote
    @program = nil # path of the debuggee, nil when its Ruby files cannot be told (remember_program)
    @client_function_breakpoints = [] # the function breakpoints the client set last
    @cfunc_step = nil # nil, :waiting, :running, :entering or :returning (see mrb_dapproxy_cfunc.rb)
    @cfunc_target = nil
    @in_cfunc = false
    @mruby_caller_ids = [] # ids of the Ruby frames above the current one (they have no variables yet)
  end

  def setup_mruby_breakpoint(config)
    @mruby_code_fetch_source = nil
    unless config[:mrb_debug_path].nil?
      @mruby_code_fetch_source = DAP::Type::Source.new(config[:mrb_debug_path]).to_h
    end
    @mruby_code_fetch_line = 0
    unless config[:mrb_debug_line].nil?
      @mruby_code_fetch_line = config[:mrb_debug_line]
    end
    @mruby_code_fetch_bp = nil
    if !@mruby_code_fetch_source.nil? && !@mruby_code_fetch_line.nil?
      @mruby_code_fetch_bp = MrubyBreakpoint.new(@mruby_code_fetch_source['path'],
                                                 @mruby_code_fetch_line,
                                                 MRUBY_CODE_FETCH_FUNC,
                                                 @debugger_config[:condition_prefix])
    end
  end

  def setup_logfile(config)
    @logger = $stderr
    unless config[:logfile].nil?
      @logger = File.open(config[:logfile], 'w')
    end
    @logger.puts config
  end

  def setup_debugger(config)
    adapter_args = {}
    unless config[:adapter_port].nil?
      adapter_args = { 'args' => ["--port #{config[:adapter_port]}"], 'port' => config[:adapter_port] }
    end
    @debugger = DAP::Client.new(config[:adapter], adapter_args)
    @debugger.exec_debug_adapter
    # What the adapter sent while a request of the proxy waited for its response is forwarded afterwards.
    @debugger.on_pending = lambda { |message| handle_adapter_message(message) }
    @debugger.on_timeout = lambda { |command, seconds| @logger.puts "timeout: #{command} (#{seconds}s)" }
    @debugger_config = DEFAULT_DEBUGGER_CONFIG
    if config[:adapter_type] == 'lldb'
      @debugger_config[:variable_references] = 1003
      @debugger_config[:condition_prefix] = '/nat '
      @debugger_config[:expression_prefix] = ''
      @debugger_config[:watch_evaluate] = false
    end
  end

  def setup_client_io(port)
    if port.nil?
      @client_in = $stdin
      @client_out = $stdout
      @readings.push @client_in
      return
    end

    @client_in = nil
    @client_out = nil
    @acceptor = TCPServer.open(port)
    @readings.push @acceptor
  end

  def breakpoints_r2c(message)
    return message if File.extname(message['arguments']['source']['path']) != '.rb'

    mrb_filename = message['arguments']['source']['path']
    prepare_mruby_breakpoint if @mruby_code_fetch_bp.nil?
    return message if @mruby_code_fetch_bp.nil?

    move_to_code_lines(mrb_filename, message['arguments']['breakpoints'])
    @mruby_code_fetch_bp.clear_breakpoints(mrb_filename)
    @mruby_code_fetch_bp.set_breakpoints(mrb_filename, message['arguments']['breakpoints'])
    #    message['command'] = 'setFunctionBreakpoints'
    message['arguments'] = @mruby_code_fetch_bp.c_breakpoints_line
    # The request now holds the breakpoints of every file; the response gives the client back
    # only those of this file (breakpoints_c2r).
    @ruby_breakpoint_requests[message['seq']] = true
    message
  end

  # A breakpoint on a line without code would never stop: it goes to the next line that has code.
  # It stays where it is when the file cannot be compiled or no code follows.
  def move_to_code_lines(filename, breakpoints)
    return if breakpoints.empty?

    lines = DapProxy.code_lines(filename)
    return if lines.nil?

    breakpoints.each do |bp|
      line = lines.select { |l| l >= bp['line'] }.min
      bp['line'] = line unless line.nil?
    end
  end

  def launch_r2c(message)
    arguments = message['arguments']
    program_args = arguments['args']
    return message if program_args.nil?

    cwd = arguments['cwd']
    cwd = File.expand_path('.') if cwd.nil? || cwd.empty?
    program_args.each_with_index do |arg, index|
      next unless File.extname(arg) == '.rb'

      program_args[index] = File.expand_path(arg, cwd)
    end
    message
  end

  # The program is looked at for the Ruby files it was built from (program_has_file?), unless it is
  # started with a script: the script and the files it loads are not in the program.
  def remember_program(arguments)
    program = arguments['program']
    script = (arguments['args'] || []).any? { |arg| File.extname(arg) == '.rb' }
    @program = program.nil? || script ? nil : File.expand_path(program)
  end

  # Whether the program holds the path of a Ruby file, as it does for each file built into it with
  # enable_debug. nil when that cannot be told.
  def program_has_file?(path)
    return nil if @program.nil?

    File.open(@program, 'rb') { |f| f.read }.include?(path)
  rescue StandardError
    nil
  end

  def missing_file_answer
    { 'verified' => false,
      'message' => "not built into #{File.basename(@program)}, or built without enable_debug" }
  end

  # The response to a Ruby file's setBreakpoints holds one native breakpoint, first, for the Ruby
  # breakpoints of every file (c_breakpoints_line). Each breakpoint of this file is answered with it,
  # with this file's source and its Ruby line. A response whose request breakpoints_r2c did not
  # rewrite is passed on as it is.
  def breakpoints_c2r(message)
    return message if @ruby_breakpoint_requests.delete(message['request_seq']).nil?

    org_req = @request_buffer.find { |req| req['seq'] == message['request_seq'] }
    native = message['body'].nil? ? nil : message['body']['breakpoints']
    return message if org_req.nil? || native.nil?

    org_source = org_req['arguments']['source']
    ruby_bp = native[0] || {}
    ruby_bp = ruby_bp.merge(missing_file_answer) if program_has_file?(org_source['path']) == false
    message['body']['breakpoints'] = org_req['arguments']['breakpoints'].map do |bp|
      ruby_bp.merge('source' => org_source, 'line' => bp['line'])
    end
    message
  end

  def prepare_mruby_breakpoint
    # @mruby_code_fetch_bp = MrubyBreakpoint.new(MRUBY_CODE_FETCH_FUNC)
    # setFunctionBreakpoints replaces them all: the client's function breakpoints are sent with the
    # hook, then again without it, so that they are kept.
    client_bps = @client_function_breakpoints || []
    bp = DAP::Type::FunctionBreakpoint.new(MRUBY_CODE_FETCH_FUNC)
    @debugger.setFunctionBreakpoints({ 'breakpoints' => [bp] + client_bps }) do |res|
      @logger.puts res
      if res['success'] && !res['body']['breakpoints'][0]['source'].nil?
        @mruby_code_fetch_source = res['body']['breakpoints'][0]['source']
        @mruby_code_fetch_line = res['body']['breakpoints'][0]['line'].to_i
        @mruby_code_fetch_bp = MrubyBreakpoint.new(@mruby_code_fetch_source['path'],
                                                   @mruby_code_fetch_line, MRUBY_CODE_FETCH_FUNC)
      end
    end
    @debugger.setFunctionBreakpoints({ 'breakpoints' => client_bps }) do |res|
    end
  end

  def delete_temporary_breakpoint
    return message if @mruby_code_fetch_bp.nil?

    @mruby_code_fetch_bp.use_stepin_breakpoint = false
    @mruby_code_fetch_bp.use_next_breakpoint = false
    @mruby_code_fetch_bp.use_stepout_breakpoint = false
    @debugger.setBreakpoints(@mruby_code_fetch_bp.c_breakpoints_line) do |res|
    end
  end

  def stop_at_mruby_code?
    return false if @last_stack.nil? || @last_stack['source'].nil?

    path = @last_stack['source']['path']
    return false if path.nil?
    return true if File.extname(path) == '.rb'

    false
  end

  def process_client
    headers, message = recv_message(@client_in)
    return if headers == {}

    @logger.puts '---------->'
    @logger.puts message
    if message['type'] == 'request'
      @request_buffer.push message.dup
      case message['command']
      when 'launch'
        remember_program(message['arguments'])
        message = launch_r2c(message)
      when 'attach'
        remember_program(message['arguments'])
      when 'setBreakpoints'
        message = breakpoints_r2c(message)
      when 'setFunctionBreakpoints'
        message = mruby_set_function_breakpoints(message)
      when 'stepIn'
        message = mruby_step_in(message)
      when 'next'
        message = mruby_next(message)
      when 'stepOut'
        message = mruby_step_out(message)
      when 'scopes'
        message = mruby_scopes(message)
        return if message.nil?
      when 'variables'
        message = mruby_variables(message)
        return if message.nil?
      when 'stackTrace'
        message = mruby_stack_trace(message)
      end
    end
    @logger.puts "\t==========>"
    @logger.puts message
    @debugger.send_message(message)
  end

  # The source of a Ruby frame. The debug information of mruby's own files (mrblib/array.rb ...) holds a
  # path relative to the mruby root; Source.new would turn it into a path under the directory the proxy
  # was started in, which does not exist. A relative path is passed on as it is: the client knows where
  # to look for it (the editor asks for the source root).
  def mruby_frame_source(filename)
    return DAP::Type::Source.new(filename).to_h if filename[0, 1] == '/'

    { 'path' => filename, 'name' => File.basename(filename) }
  end

  # The response to the whole stack (mruby_stack_trace). At a Ruby line the Ruby frames come first and
  # the native ones follow, marked subtle; then the range the client asked for is cut from that list.
  def add_mruby_stack(message)
    return message if message['success'] == false

    native = message['body']['stackFrames']
    return message if native.empty?

    start_frame, levels = requested_stack_range(message)
    @mruby_caller_ids = []
    @last_stack = native[0]
    top = native[0]['name'] == MRUBY_CODE_FETCH_FUNC ? mruby_top_frame(native[0]) : nil
    ruby_count = top.nil? ? 0 : mruby_ruby_frames(top, native[0]['id'])
    # all of them, also those outside of the range asked for this time
    (1...ruby_count).each { |i| @mruby_caller_ids.push top['id'] - i }

    native_total = message['body']['totalFrames'] || native.size
    total = ruby_count + native_total
    last = levels > 0 ? [start_frame + levels, total].min : total
    frames = []
    (start_frame...last).each do |i|
      if i < ruby_count
        frames.push(i == 0 ? top : mruby_caller_frame(top, i, native[0]['id']))
      else
        frame = native[i - ruby_count]
        next if frame.nil?

        frame = frame.merge('presentationHint' => 'subtle') unless top.nil?
        frames.push frame
      end
    end
    @last_stack = top unless top.nil?
    message['body']['stackFrames'] = frames
    message['body']['totalFrames'] = total
    message
  end

  # [startFrame, levels] the client asked for; levels 0 means all
  def requested_stack_range(message)
    start_frame = 0
    levels = 0
    @request_buffer.select { |req| req['seq'] == message['request_seq'] }.each do |org_req|
      next if org_req['arguments'].nil?

      start_frame = org_req['arguments']['startFrame'] || 0
      levels = org_req['arguments']['levels'] || 0
    end
    [start_frame, levels]
  end

  # The frame of the Ruby line being run, from the variables of mruby-debug, or nil.
  def mruby_top_frame(native_frame)
    top = { 'column' => 1, 'id' => native_frame['id'] - 1, 'name' => '[mruby]' }
    @debugger.scopes({ 'frameId' => native_frame['id'] }) do |res|
      @logger.puts res
      return nil if res['success'] == false
    end
    @debugger.variables({ 'variablesReference' => @debugger_config[:variable_references] }) do |res|
      @logger.puts res
      return nil unless res['success']

      res['body']['variables'].each do |var|
        if var['name'] == 'filename'
          top['source'] = mruby_frame_source(var['value'].split(' ')[-1].gsub('"', ''))
        end
        top['line'] = var['value'].to_i if var['name'] == 'line'
        @last_ciidx = var['value'].to_i if var['name'] == 'ciidx'
      end
    end
    return nil if top['source'].nil? || top['line'].nil?

    top
  end

  # The number of Ruby frames, and the name of the current one. 1 when mruby-debug in the debuggee
  # has no call stack helpers: the current frame alone, as before.
  def mruby_ruby_frames(top, frame_id)
    res = mruby_evaluate('mrb_debug_get_frame_count(mrb)', frame_id)
    return 1 if res.nil? || !res['success']

    count = res['body']['result'].to_s.split(' ')[-1].to_i
    return 1 if count <= 0

    info = mruby_frame_info(0, frame_id)
    top['name'] = info[0] unless info.nil?
    count
  end

  # ["label", "file", "line"] from mruby-debug, or nil
  def mruby_frame_info(index, frame_id)
    res = mruby_evaluate("mrb_debug_get_frame(mrb, #{index})", frame_id)
    return nil if res.nil? || !res['success']

    info = parse_mruby_expr(res['body']['result'])
    return nil unless info.is_a?(Array) && info.size == 3

    info
  end

  def mruby_caller_frame(top, index, frame_id)
    frame = { 'column' => 1, 'id' => top['id'] - index, 'name' => '[mruby]', 'line' => 0 }
    info = mruby_frame_info(index, frame_id)
    return frame if info.nil?

    frame['name'] = info[0]
    unless info[1].empty?
      frame['source'] = mruby_frame_source(info[1])
      frame['line'] = info[2].to_i
    end
    frame
  end

  def restore_response(message)
    @request_buffer.select { |req| req['seq'] == message['request_seq'] }.each do |org_req|
      message['command'] = org_req['command']
    end
    message
  end

  def process_adapter
    message = @debugger.poll_message
    return if message.nil? # still arriving

    handle_adapter_message(message)
  end

  def handle_adapter_message(message)
    @logger.puts "\t<----------"
    @logger.puts message
    if message['type'] == 'event'
      case message['event']
      when 'stopped'
        return if cfunc_step_stopped(message)

        if !@mruby_code_fetch_bp.nil? && @mruby_code_fetch_bp.use_temporary_breakpoint
          delete_temporary_breakpoint
        end
      when 'exited'
        @cfunc_step = nil
        @in_cfunc = false
      when 'terminated'
        @cfunc_step = nil
        @in_cfunc = false
        terminate(message)
      end
    end
    if message['type'] == 'response'
      case message['command']
      when 'setBreakpoints', 'setFunctionBreakpoints'
        message = breakpoints_c2r(message) unless @mruby_code_fetch_bp.nil?
      when 'stackTrace'
        message = add_mruby_stack(message) unless @mruby_code_fetch_bp.nil?
      when 'stepIn', 'next'
        message = restore_response(message) unless @mruby_code_fetch_bp.nil?
      end
    end
    @request_buffer.delete_if { |request| request['seq'] == message['request_seq'] }
    @logger.puts '<=========='
    @logger.puts message
    send_message(@client_out, message)
    shutdown_adapter if disconnect_response?(message)
  end

  # The adapter shuts itself down after it has answered a disconnect request.
  def disconnect_response?(message)
    message['type'] == 'response' && message['command'] == 'disconnect'
  end

  def shutdown_adapter
    @logger.puts 'disconnected: stopping the debug adapter'
    @debugger.stop_adapter
    exit
  end

  def terminate(message)
    send_message(@client_out, message)
    exit
  end

  def run
    loop do
      readable, _writable = IO.select(@readings)
      readable.each do |ri|
        if ri == @acceptor
          @logger.puts 'accept'
          @client_in = @acceptor.accept
          @client_out = @client_in
          @readings.push @client_in
        end
        if ri == @client_in
          process_client
        elsif ri == @debugger.io
          begin
            process_adapter
          rescue EOFError
            @logger.puts 'the debug adapter closed the connection'
            exit
          end
        end
      end
    end
  end
end

def show_help
  puts "Usage: #{$PROGRAM_NAME} [options]"
  puts '    -l, --lldb_vscode_path PATH'
  puts '    --adapter_port PORT'
  puts '    -p, --port PORT'
  puts '    --mrb_debug_path PATH'
  puts '    --mrb_debug_line LINE'
  puts '    --logfile FILE'
  puts '    -i'
  puts '    --help'
end

def __main__(argv)
  config = DapProxy::DEFAULT_CONFIG.dup
  i = 0
  while i < argv.length
    case argv[i]
    when '-l', '--lldb_vscode_path'
      i += 1
      config[:adapter] = argv[i] unless argv[i].nil?
    when '--adapter_port'
      i += 1
      config[:adapter_port] = argv[i] unless argv[i].nil?
    when '--adapter_type'
      i += 1
      config[:adapter_type] = argv[i] unless argv[i].nil?
    when '-p', '--port'
      i += 1
      config[:client_port] = argv[i].to_i unless argv[i].nil?
    when '--mrb_debug_path'
      i += 1
      config[:mrb_debug_path] = argv[i] unless argv[i].nil?
    when '--mrb_debug_line'
      i += 1
      config[:mrb_debug_line] = argv[i].to_i unless argv[i].nil?
    when '--logfile'
      i += 1
      config[:logfile] = argv[i] unless argv[i].nil?
    when '-i'
      DapShell.new(config).run
    when '-h', '--help'
      show_help
      exit
    else
      warn "Unknown option: #{argv[i]}"
      show_help
      return
    end
    i += 1
  end
  DapProxy.new(config).run
end
