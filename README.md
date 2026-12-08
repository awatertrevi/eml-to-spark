# eml-to-spark

Open `.eml` files with [Spark Desktop](https://sparkmailapp.com/) on Windows.

Spark for Windows can't open `.eml` files: it ignores files passed to it. This small helper fills that gap. When you
double-click an `.eml` file, it:

1. Parses the message: headers (including RFC 2047 encoded words), multipart bodies, quoted-printable and base64
   encodings, character sets, and HTML-only mails (converted to text).
2. Uses the `spark` command-line tool that ships with Spark Desktop to create a new draft:
   - **Subject:** `Fwd: <original subject>`
   - **Body:** a forwarded-message header (From, Date, Subject, To, Cc) followed by the quoted text
   - **Attachment:** the original `.eml` file
3. Opens that draft in Spark and brings Spark to the front, starting Spark first if it isn't running.

Errors are shown in a message box and logged to `%LOCALAPPDATA%\Programs\EmlToSpark\EmlToSpark.log`.

## Requirements

- Windows 10/11 with .NET Framework 4.x (built in)
- Spark Desktop installed per user (the default, in `%LOCALAPPDATA%\Programs\SparkDesktop`)
- The Spark CLI needs **triage** access to create drafts: in Spark go to **Settings → Connect AI agents** and set the
  account's access to *triage*. With read-only access, Spark refuses with `failed to create or load draft email`.

## Install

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

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

## Testing the parser

`samples\` contains a few test messages. To see the draft subject and body the helper would create, without calling
Spark:

```powershell
& "$env:LOCALAPPDATA\Programs\EmlToSpark\EmlToSpark.exe" --preview .\samples\multipart-with-attachment.eml preview.txt
```

## How it works

- `spark draft --subject=… --body=… --attach=…` creates the draft. Values use the `--option=value` form, so text that
  starts with `-` isn't mistaken for an option.
- The CLI returns a `https://sparkmailapp.com/dpl/bl?token=…` link for the new draft. The helper hands it to
  `Spark Desktop.exe --win-open-url -- <link>`, the same entry point Spark uses for `mailto:` links, which opens the
  draft in the running instance.

Not affiliated with Readdle or Spark Mail Limited.
