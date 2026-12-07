export const ping: () => string;

export const version: () => string;

export const initEngine: (dataDir: string) => string;

export const invoke: (op: string, payloadJson: string) => Promise<string>;

export const subscribeEvents: (callback: (err: Error | null, eventJson: string) => void) => void;
