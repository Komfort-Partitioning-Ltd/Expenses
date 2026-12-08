// Reads a .env file with Node's own parser (the same one `node --env-file` uses), so the deploy
// scripts check exactly the values the app will see. Prints them as JSON for PowerShell to read;
// it is only ever captured into a variable, never shown.
//   node deploy\read-env.js .env
const fs = require('fs');
const { parseEnv } = require('util');
const file = process.argv[2] || '.env';
const text = fs.readFileSync(file, 'utf8').replace(/^﻿/, ''); // ignore a byte-order mark from Notepad
process.stdout.write(JSON.stringify(parseEnv(text)));
