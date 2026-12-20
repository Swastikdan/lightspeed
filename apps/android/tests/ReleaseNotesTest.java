package local.lightspeed;

public final class ReleaseNotesTest {
  public static void main(String[] args) {
    String notes =
        "**Update both apps.**\n"
            + "- Copy files. More detail.\n"
            + "- Use **Auto-reconnect**.\n"
            + "[Pull request #10](url)";
    if (!ReleaseNotes.summary(notes)
        .equals("• Update both apps.\n• Copy files.\n• Use Auto-reconnect."))
      throw new AssertionError();
    if (!ReleaseNotes.summary("[Pull request #10](url)").isEmpty()) throw new AssertionError();
  }
}
