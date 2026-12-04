import type * as MoonBit from "./moonbit.d.ts";

export function dispatch_event(handler_id: MoonBit.Int,
                               payload: MoonBit.String): MoonBit.String;

export function start(): MoonBit.String;
