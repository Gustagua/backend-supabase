declare const Deno: {
  env: {
    get(name: string): string | undefined;
  };
  serve(handler: (req: Request) => Response | Promise<Response>): unknown;
  test(name: string, fn: () => void | Promise<void>): void;
};

declare module 'https://esm.sh/@supabase/supabase-js@2.55.0' {
  export const createClient: any;
}

declare module 'jsr:@supabase/supabase-js@2' {
  export const createClient: any;
}