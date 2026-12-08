# eml-to-spark

Open `.eml` files with [Spark Desktop](https://sparkmailapp.com/) on Windows and macOS.

Spark Desktop can't open `.eml` files: it ignores files passed to it, on both platforms. This small helper fills that
gap. When you double-click an `.eml` file, it:

1. Parses the message: headers (including RFC 2047 encoded words), multipart bodies, quoted-printable and base64
   encodings, character sets, and HTML-only mails (converted to text).
2. Uses the `spark` command-line tool that ships with Spark Desktop to create a new draft:
   - **Subject:** `Fwd: <original subject>`
   - **Body:** a forwarded-message header (From, Date, Subject, To, Cc) followed by the quoted text
   - **Attachment:** the original `.eml` file
3. Opens that draft in Spark and brings Spark to the front, starting Spark first if it isn't running.

On macOS, an `.eml` that an application prepared for you to send (marked with the `X-Unsent: 1` header) becomes that
draft itself instead of a forward: recipients, subject, HTML or text body and attachments are taken over as they are,
and the draft is created in the Spark account that matches the `From` address, if there is one. The Windows helper
doesn't do this yet and forwards every `.eml`.

## Requirements

- Spark Desktop, with **triage** access for its CLI so it can create drafts: in Spark go to
  **Settings → Connect AI agents** and set the account's access to *triage*. With read-only access, Spark refuses with
  `failed to create or load draft email`.
- **Windows:** Windows 10/11 with .NET Framework 4.x (built in), Spark installed per user (the default, in
  `%LOCALAPPDATA%\Programs\SparkDesktop`)
- **macOS:** macOS 12 or later, Spark Desktop in `/Applications`, and the Xcode Command Line Tools to build
  (`xcode-select --install`)

## Install

### Windows

```powershell
git clone https://github.com/awatertrevi/eml-to-spark.git
cd eml-to-spark
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

The script compiles `src\EmlToSpark.cs` with the C# compiler included in .NET Framework, installs the result to
`%LOCALAPPDATA%\Programs\EmlToSpark`, and registers it for `.eml` files for the current user. No admin rights are
needed.

Windows doesn't let programs silently make themselves the default app. If Windows asks which app to use the first time
you open an `.eml`, pick **Spark (open .eml as draft)** and tick **Always**. You can also set it under
**Settings → Apps → Default apps**.

### macOS

```sh
git clone https://github.com/awatertrevi/eml-to-spark.git
cd eml-to-spark
./install.sh
```

The script compiles `mac/EmlToSpark.swift` into a universal app (Apple silicon and Intel), installs it to
`~/Applications/EmlToSpark.app`, and makes it the default app for `.eml` files. No admin rights are needed. The app
has no window or Dock icon: it creates the draft and quits.

If the default doesn't stick, select an `.eml` file in Finder, choose **File → Get Info**, pick **EmlToSpark** under
**Open with** and click **Change All**.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

```sh
./uninstall.sh
```

## Troubleshooting

Errors are shown in a dialog and logged, together with the result of every draft:

- Windows: `%LOCALAPPDATA%\Programs\EmlToSpark\EmlToSpark.log`
- macOS: `~/Library/Logs/EmlToSpark.log`

## Testing the parser

`samples\` contains a few test messages. To see the draft the helper would create, without calling Spark:

```powershell
& "$env:LOCALAPPDATA\Programs\EmlToSpark\EmlToSpark.exe" --preview .\samples\multipart-with-attachment.eml preview.txt
```

```sh
~/Applications/EmlToSpark.app/Contents/MacOS/EmlToSpark --preview samples/unsent-with-attachment.eml
```

## How it works

- `spark draft --subject=… --body=… --attach=…` creates the draft. Values use the `--option=value` form, so text that
  starts with `-` isn't mistaken for an option.
- The CLI returns a `https://sparkmailapp.com/dpl/bl?token=…` link for the new draft. On Windows the helper hands it
  to `Spark Desktop.exe --win-open-url -- <link>`, the same entry point Spark uses for `mailto:` links. On macOS it
  opens the link with Spark Desktop directly, so no browser is involved.
- Starting Spark: on Windows the helper waits a fixed 8 seconds and retries the draft while Spark reports that it
  isn't ready. On macOS it polls the CLI (`spark accounts`) until Spark answers, for up to 90 seconds.
- On macOS attachments are handed to Spark from a temporary folder, because Spark may not be allowed to read the
  folder the `.eml` is in (Downloads, Desktop). Spark copies them into the draft.
- A prepared (`X-Unsent`) message is passed to Spark as a single HTML block. Spark's CLI takes a markdown body and
  passes HTML through, so nothing in the original is reinterpreted as markdown.

Not affiliated with Readdle or Spark Mail Limited.
