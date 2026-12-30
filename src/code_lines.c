/*
** code_lines.c - the lines of a Ruby file that have code
**
** The debuggee stops only at a line that has mruby code. The file is compiled here, not run, and
** the line numbers are read from its debug information.
*/

#include <stdio.h>
#include "mruby.h"
#include "mruby/array.h"
#include "mruby/class.h"
#include "mruby/compile.h"
#include "mruby/debug.h"
#include "mruby/irep.h"
#include "mruby/proc.h"

/* Adds the lines of irep and of the methods and blocks in it (not sorted, a line may come twice). */
static void
code_lines_of_irep(mrb_state *mrb, const mrb_irep *irep, mrb_value lines) {
  int32_t prev = -1;
  uint32_t pc;
  int i;

  for (pc = 0; pc < irep->ilen; pc++) {
    int32_t line = mrb_debug_get_line(mrb, irep, pc);
    if (line > 0 && line != prev) {
      mrb_ary_push(mrb, lines, mrb_fixnum_value(line));
    }
    prev = line;
  }
  for (i = 0; i < irep->rlen; i++) {
    code_lines_of_irep(mrb, irep->reps[i], lines);
  }
}

/* DapProxy.code_lines(path): an array of line numbers, nil when the file cannot be read or compiled */
static mrb_value
dap_proxy_code_lines(mrb_state *mrb, mrb_value self) {
  const char *path;
  FILE *fp;
  mrb_ccontext *cxt;
  struct mrb_parser_state *parser;
  mrb_value lines = mrb_nil_value();

  mrb_get_args(mrb, "z", &path);
  fp = fopen(path, "rb");
  if (fp == NULL) {
    return lines;
  }
  cxt = mrb_ccontext_new(mrb);
  cxt->capture_errors = TRUE;
  mrb_ccontext_filename(mrb, cxt, path);
  parser = mrb_parse_file(mrb, fp, cxt);
  fclose(fp);
  if (parser != NULL && parser->nerr == 0) {
    struct RProc *proc = mrb_generate_code(mrb, parser);
    if (proc != NULL) {
      lines = mrb_ary_new(mrb);
      code_lines_of_irep(mrb, proc->body.irep, lines);
    }
  }
  if (parser != NULL) {
    mrb_parser_free(parser);
  }
  mrb_ccontext_free(mrb, cxt);
  return lines;
}

void
mrb_mruby_bin_dap_proxy_gem_init(mrb_state *mrb) {
  struct RClass *proxy = mrb_define_class(mrb, "DapProxy", mrb->object_class);
  mrb_define_class_method(mrb, proxy, "code_lines", dap_proxy_code_lines, MRB_ARGS_REQ(1));
}

void
mrb_mruby_bin_dap_proxy_gem_final(mrb_state *mrb) {
}
