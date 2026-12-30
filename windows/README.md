# Copilot usage widget

A small floating window that shows your GitHub Copilot AI credit usage for the month, with a daily chart by model.

It runs on Windows PowerShell 5.1 and WPF, which are included with Windows, so there is nothing to install. It only works for Copilot plans billed to your personal account.

## Set up

1. Double-click `windows/Start Widget.vbs`.
2. Select **Create token on GitHub**. The form opens with read-only **Plan** access already chosen.
3. Generate the token, paste it into the widget, choose your plan and select **Save**.

The first load makes about 32 requests to fetch your daily history. After that it refreshes every 30 seconds, fetching only the current month and the last three days. That uses about 600 of the 5,000 API requests GitHub allows your account each hour. You can change the interval in settings; at the 10-second minimum it uses about 1,800. If a refresh fails, the widget waits longer between attempts, up to 10 minutes.

To preview the widget with made-up data:

```powershell
powershell -STA -File .\windows\CopilotUsage.ps1 -Demo
```

## Use

- Drag any empty area to move the window. It remembers its position.
- The pin button turns always-on-top on or off. When it is off, the widget also appears in the taskbar.
- The arrow button hides or shows the chart.
- Point at a day to see its usage by model. Click to keep it selected.
- With the chart focused, use the left and right arrow keys to change day and Esc to clear the selection.
- **Pace** compares your running total with an even spread of your allowance across the month. The white tick on the usage bar marks the same even pace.
- The bar turns amber when you are on course to exceed your allowance, and red once you reach it.

## Start with Windows

A shortcut named `Copilot usage widget` in your Startup folder opens the widget when you sign in. To find it, press Win+R and enter `shell:startup`.

- To stop it, delete the shortcut or turn it off in Task Manager under **Startup apps**.
- If you move this folder, recreate the shortcut so it points to the new location of `windows/Start Widget.vbs`.

## About the numbers

- Usage comes from GitHub's [AI credit usage API](https://docs.github.com/en/rest/billing/usage). How soon new usage appears depends on GitHub.
- The API does not report your allowance. The plan presets are Pro 1,500, Pro+ 7,000 and Max 20,000 credits. GitHub can change these amounts, so choose **Custom** if yours differs.
- The allowance resets at 00:00 UTC on the first of the month. The widget treats each day as a UTC day.

## Data

Everything is stored in `%LOCALAPPDATA%\CopilotUsageWidget`:

| File | Contents |
| --- | --- |
| `token.dat` | Your token, encrypted so that only your Windows account on this PC can read it |
| `settings.json` | Allowance, refresh interval, always-on-top choice and window position |
| `usage-cache.json` | Downloaded usage history |
| `error.log` | Unexpected errors, if any |

To remove the widget, close it, delete that folder, this one and the Startup shortcut, then revoke the token on GitHub.

## Test

```powershell
Invoke-Pester .\windows\tests
```

The tests use the Pester 3.4 syntax that ships with Windows.
