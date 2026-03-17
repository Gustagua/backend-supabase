interface LoggerContext {
  readonly [key: string]: unknown;
}

export function logInfo(message: string, ctx: LoggerContext = {}): void {
  console.log(JSON.stringify({ level: 'info', message, ...ctx }));
}

export function logWarn(message: string, ctx: LoggerContext = {}): void {
  console.warn(JSON.stringify({ level: 'warn', message, ...ctx }));
}

export function logError(message: string, ctx: LoggerContext = {}): void {
  console.error(JSON.stringify({ level: 'error', message, ...ctx }));
}
