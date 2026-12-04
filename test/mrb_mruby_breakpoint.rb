# The Ruby breakpoints of every file are one native breakpoint whose conditions are joined by ||.
def ruby_breakpoint_conditions(mrb_bp)
  native = mrb_bp.c_breakpoints_line['breakpoints']
  return [] if native.empty?

  native[0]['condition'].split(' || ')
end

assert('add_breakpoint') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function')
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 10 })
  assert_equal 1, mrb_bp.c_breakpoints_line['breakpoints'].size
  assert_equal 4, mrb_bp.c_breakpoints_line['breakpoints'][0]['line']
  assert_equal '(line==10 && (int)strcmp(filename,"foo.rb")==0)',
               mrb_bp.c_breakpoints_line['breakpoints'][0]['condition']

  mrb_bp.add_breakpoint('foo.rb', { 'line' => 20 })
  mrb_bp.add_breakpoint('bar.rb', { 'line' => 30 })
  assert_equal 1, mrb_bp.c_breakpoints_line['breakpoints'].size
  assert_equal 4, mrb_bp.c_breakpoints_line['breakpoints'][0]['line']
  assert_equal ['(line==10 && (int)strcmp(filename,"foo.rb")==0)',
                '(line==20 && (int)strcmp(filename,"foo.rb")==0)',
                '(line==30 && (int)strcmp(filename,"bar.rb")==0)'],
               ruby_breakpoint_conditions(mrb_bp)
end

assert('del_breakpoint') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function')
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 10 })
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 20 })
  mrb_bp.add_breakpoint('bar.rb', { 'line' => 30 })

  mrb_bp.del_breakpoint('baz.rb', { 'line' => 40 })
  assert_equal 3, ruby_breakpoint_conditions(mrb_bp).size

  mrb_bp.del_breakpoint('foo.rb', { 'line' => 50 })
  assert_equal 3, ruby_breakpoint_conditions(mrb_bp).size

  mrb_bp.del_breakpoint('foo.rb', { 'line' => 20 })
  assert_equal 2, ruby_breakpoint_conditions(mrb_bp).size

  mrb_bp.del_breakpoint('bar.rb', { 'line' => 30 })
  assert_equal ['(line==10 && (int)strcmp(filename,"foo.rb")==0)'], ruby_breakpoint_conditions(mrb_bp)
end

assert('no native breakpoint when no Ruby breakpoint is left') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function')
  assert_equal [], mrb_bp.c_breakpoints_line['breakpoints']

  mrb_bp.set_breakpoints('foo.rb', [{ 'line' => 10 }])
  mrb_bp.clear_breakpoints('foo.rb')
  assert_equal [], mrb_bp.c_breakpoints_line['breakpoints']
end

assert('the condition prefix comes once, before the joined conditions') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function', '/nat ')
  mrb_bp.set_breakpoints('foo.rb', [{ 'line' => 10 }, { 'line' => 20 }])
  assert_equal '/nat (line==10 && (int)strcmp(filename,"foo.rb")==0) || ' \
               '(line==20 && (int)strcmp(filename,"foo.rb")==0)',
               mrb_bp.c_breakpoints_line['breakpoints'][0]['condition']
end

assert('the temporary breakpoints for next and finish follow the Ruby one') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function')
  mrb_bp.use_next_breakpoint = true
  assert_equal [2], mrb_bp.c_breakpoints_line['breakpoints'].map { |bp| bp['line'] }

  mrb_bp.set_breakpoints('foo.rb', [{ 'line' => 10 }])
  mrb_bp.use_stepout_breakpoint = true
  assert_equal [4, 2, 3], mrb_bp.c_breakpoints_line['breakpoints'].map { |bp| bp['line'] }
end

assert('use_temporary_breakpoint') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function')
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 10 })
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 20 })
  mrb_bp.add_breakpoint('bar.rb', { 'line' => 30 })
  assert_false mrb_bp.use_temporary_breakpoint
  assert_equal 1, mrb_bp.c_breakpoints_line['breakpoints'].size

  mrb_bp.use_next_breakpoint = true
  assert_true mrb_bp.use_temporary_breakpoint
  assert_equal 2, mrb_bp.c_breakpoints_line['breakpoints'].size
end
