assert('add_breakpoint') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function')
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 10 })
  assert_equal 1, mrb_bp.c_breakpoints_line['breakpoints'].size
  assert_equal 'line==10 && (int)strcmp(filename,"foo.rb")==0', mrb_bp.c_breakpoints_line['breakpoints'][0]['condition']

  mrb_bp.add_breakpoint('foo.rb', { 'line' => 20 })
  assert_equal 2, mrb_bp.c_breakpoints_line['breakpoints'].size
  assert_equal 'line==20 && (int)strcmp(filename,"foo.rb")==0',
               mrb_bp.c_breakpoints_line['breakpoints'][1]['condition']

  mrb_bp.add_breakpoint('bar.rb', { 'line' => 30 })
  assert_equal 3, mrb_bp.c_breakpoints_line['breakpoints'].size
  assert_equal 'line==30 && (int)strcmp(filename,"bar.rb")==0',
               mrb_bp.c_breakpoints_line['breakpoints'][2]['condition']
end

assert('del_breakpoint') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function')
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 10 })
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 20 })
  mrb_bp.add_breakpoint('bar.rb', { 'line' => 30 })

  mrb_bp.del_breakpoint('baz.rb', { 'line' => 40 })
  assert_equal 3, mrb_bp.c_breakpoints_line['breakpoints'].size

  mrb_bp.del_breakpoint('foo.rb', { 'line' => 50 })
  assert_equal 3, mrb_bp.c_breakpoints_line['breakpoints'].size

  mrb_bp.del_breakpoint('foo.rb', { 'line' => 20 })
  assert_equal 2, mrb_bp.c_breakpoints_line['breakpoints'].size

  mrb_bp.del_breakpoint('bar.rb', { 'line' => 30 })
  assert_equal 1, mrb_bp.c_breakpoints_line['breakpoints'].size
end

assert('breakpoint_range gives the place of a file in c_breakpoints_line') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function')
  mrb_bp.set_breakpoints('foo.rb', [{ 'line' => 10 }, { 'line' => 20 }])
  mrb_bp.set_breakpoints('bar.rb', [{ 'line' => 30 }])
  assert_equal [0, 2], mrb_bp.breakpoint_range('foo.rb')
  assert_equal [2, 1], mrb_bp.breakpoint_range('bar.rb')
  assert_equal 'line==30 && (int)strcmp(filename,"bar.rb")==0',
               mrb_bp.c_breakpoints_line['breakpoints'][2]['condition']

  mrb_bp.clear_breakpoints('foo.rb')
  assert_equal [0, 0], mrb_bp.breakpoint_range('foo.rb')
  assert_equal [0, 1], mrb_bp.breakpoint_range('bar.rb')
  assert_equal [1, 0], mrb_bp.breakpoint_range('baz.rb')
end

assert('use_temporary_breakpoint') do
  mrb_bp = MrubyBreakpoint.new('a', 1, 'mrb_debug_breakpoint_function')
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 10 })
  mrb_bp.add_breakpoint('foo.rb', { 'line' => 20 })
  mrb_bp.add_breakpoint('bar.rb', { 'line' => 30 })
  assert_equal 3, mrb_bp.c_breakpoints_line['breakpoints'].size

#  mrb_bp.use_temporary_breakpoint = true
#  assert_equal 4, mrb_bp.c_breakpoints['breakpoints'].size
end
