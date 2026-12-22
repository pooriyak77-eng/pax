const { app, BrowserWindow, ipcMain } = require('electron');
const fs = require('fs');
const path = require('path');

const file = () => path.join(app.getPath('documents'), 'Kartabl', 'letters.json');

ipcMain.on('load', (e) => {
  try {
    const data = fs.existsSync(file()) ? JSON.parse(fs.readFileSync(file(), 'utf8')) : null;
    e.returnValue = { data, file: file() };
  } catch (err) {
    e.returnValue = { error: true };
  }
});

ipcMain.on('save', (e, data) => {
  try {
    const f = file();
    fs.mkdirSync(path.dirname(f), { recursive: true });
    if (fs.existsSync(f)) fs.copyFileSync(f, f + '.bak');
    fs.writeFileSync(f + '.tmp', JSON.stringify(data, null, 1), 'utf8');
    fs.renameSync(f + '.tmp', f);
    e.returnValue = true;
  } catch (err) {
    e.returnValue = false;
  }
});

app.whenReady().then(() => {
  const w = new BrowserWindow({
    width: 1100, height: 800, autoHideMenuBar: true,
    webPreferences: { preload: path.join(__dirname, 'preload.js') }
  });
  w.loadFile('index.html');
});
app.on('window-all-closed', () => app.quit());
