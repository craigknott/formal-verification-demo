export type Versioned<T> = {
  readonly value: T;
  readonly version: number;
};

export interface Store<T> {
  get(key: string): Promise<Versioned<T> | undefined>;
  compareAndSet(key: string, expectedVersion: number, value: T): Promise<boolean>;
  entries(): Promise<ReadonlyArray<readonly [string, Versioned<T>]>>;
}

export class MemoryStore<T> implements Store<T> {
  readonly #records = new Map<string, Versioned<T>>();

  async get(key: string): Promise<Versioned<T> | undefined> {
    return this.#records.get(key);
  }

  async compareAndSet(key: string, expectedVersion: number, value: T): Promise<boolean> {
    const currentVersion = this.#records.get(key)?.version ?? 0;
    if (currentVersion !== expectedVersion) {
      return false;
    }
    this.#records.set(key, { value, version: currentVersion + 1 });
    return true;
  }

  async entries(): Promise<ReadonlyArray<readonly [string, Versioned<T>]>> {
    return [...this.#records];
  }
}
