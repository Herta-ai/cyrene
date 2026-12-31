///|
/// Main entry point shared by both `cmd/mem` (`mem.exe`) and `cmd/cyrene` (`cyrene.exe`).
pub async fn run(bin_name~ : String = "mem") -> Unit {
  let cli = build_cli(bin_name~)
  let outcome = cli.parse(run=false) catch {
    err => {
      let msg = "\{bin_name}: \{err}\n"
      @stdio.stderr.write(@utf8.encode(msg)) catch {
        _ => ()
      }
      return
    }
  }
  match outcome {
    @cac.ParseOutcome::Help(text) => println(text)
    @cac.ParseOutcome::Version(text) => println(text)
    @cac.ParseOutcome::Matched(ctx) =>
      if ctx.command_name.is_empty() {
        println(cli.render_help())
      } else {
        dispatch_command(ctx, bin_name~) catch {
          err =>
            if ctx.command_name == "hook" {
              // Native hooks strictly fail open with valid empty JSON and exit 0
              println("{}")
            } else {
              let msg = "\{bin_name} \{ctx.command_name} error: \{err}\n"
              @stdio.stderr.write(@utf8.encode(msg)) catch {
                _ => ()
              }
            }
        }
      }
  }
}
