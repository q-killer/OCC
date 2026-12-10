OCC Field Nation Assistant - Chrome extension (v0.5.1)
=====================================================
Runs inside your own Chrome with the Field Nation login you already have. No second browser, no extra program,
nothing listening on any network port. Talks only to app.fieldnation.com and api.telegram.org.

What it does
  Once you switch it on, every 17 minutes (06:00-20:00) it reads your Available, Routed and Assigned work - the same requests the Field
  Nation page makes when you open those lists - and judges each NEW work order by your rules:
    skip     past 22 driving miles, under $60/h effective (2 h minimum), clashes with assigned work (+-1 h),
             or pay it can't work out
    request  the posting pays $65/h or more (2 h minimum): requested as posted, whether or not travel is paid
    counter  only jobs under $65/h: blended, the job's hours (at least 2) at $65/h, then $65/h after (or the posted
             extra rate if that is higher), plus a $55 dispatch fee (covers 25 round-trip miles, then $1/mile).
             A counter never asks less than the posting, in total or per hour, and never under $185
             ($130 for the first 2 h + $55 dispatch)
  Anything not skipped goes to your phone on Telegram with the job, drive time, the reason and a link.

  It also looks after the work you already have. For each assigned work order it reads the work order and its
  messages and lists what needs you (the icon's NEEDS YOU list; the badge shows how many):
    hold      a hold you haven't acknowledged           reply     a buyer message that wants an answer
    waiting   your question, no answer for 2 days       late      15 min past the start, not checked in
    window    the agreed window ended with no visit     confirm   starts within 72 h and isn't confirmed
    return    parts go back and no return shipment with tracking is logged
    notes / tasks   checked out with empty closeout notes or open tasks
    submit    checked out over 24 h ago and not submitted (notes starting "STATUS: In progress" mean you're
              going back, so no nagging)
  Your phone hears about each item once, and gets one summary a day (07:00, or the first check after it) with
  what needs you and today's and tomorrow's work. "Send summary to phone" sends one now. Alerts only come inside
  active hours. It never presses Confirm, Acknowledge, Send or Submit: those stay yours.
  Mode is "dry": it tells you what it would do and sends nothing to Field Nation. Sending counters comes next.

Install (once, no admin)
  chrome://extensions -> Developer mode on -> Load unpacked -> this folder (Q:\OCC\tools\fn-assist\chrome)
  Pin it: puzzle-piece icon -> pin "OCC Field Nation Assistant". After an update: the reload arrow on its card.

Telegram
  Icon -> Settings & Telegram. Scan the first QR code with your phone (it opens @BotFather), send /newbot and make a
  bot just for this (not the one away mode uses: two programs can't read one bot). Paste its token -> Save token.
  Scan the second QR code and tap Start in Telegram: that pairs it, nothing to type. Then Send test notice.

If it can't use your login directly, it runs the same requests inside a Field Nation tab (yours if one is open,
otherwise a background tab on your work list that it closes straight after). If Field Nation logs you out it tells you once on Telegram.

Files
  manifest.json  what it may do          background.js  the watcher and Telegram
  rules.js       your rules              normalize.js   Field Nation's data -> what the rules read
  assigned.js    the checks on work you already have
  popup.*        the icon's window       options.*      settings and Telegram
  qr.js          the QR code maker (a copy of openadapt\qr.js; no outside code)
  test_rules.mjs, test_normalize.mjs, test_assigned.mjs
                 node <file> checks the rules against real Field Nation shapes
Automatic checks start switched off: the icon's "Start automatic checks" turns them on, "Stop automatic checks"
turns them off again (Check now always works). Remove it entirely: chrome://extensions -> switch it off.
