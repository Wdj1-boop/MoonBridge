import { createApplication } from './app.mjs';

const app = await createApplication();
const address = await app.start();
const url = `http://${app.config.server.host}:${address.port}`;
console.log(`\nMoonBridge Control is ready: ${url}`);
console.log(`Demo users: admin / sales / finance (password: Demo@12345)`);
console.log(`Mode: ${app.config.auth.demoMode ? 'DEMO' : 'AUTH'}; database: ${app.databaseStatus.active}`);
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, async () => { console.log('\nStopping MoonBridge Control...'); await app.close(); process.exit(0); });

export { app, url };
