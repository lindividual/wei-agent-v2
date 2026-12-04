function _M0TP33wei4deng4demo7Message(param0, param1, param2, param3) {
  this.id = param0;
  this.author = param1;
  this.body = param2;
  this.outgoing = param3;
}
function _M0DTP33wei4deng4core4Prop5Width(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop5Width.prototype.$tag = 0;
function _M0DTP33wei4deng4core4Prop6Height(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop6Height.prototype.$tag = 1;
function _M0DTP33wei4deng4core4Prop3Gap(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop3Gap.prototype.$tag = 2;
function _M0DTP33wei4deng4core4Prop7Padding(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop7Padding.prototype.$tag = 3;
function _M0DTP33wei4deng4core4Prop8FontSize(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop8FontSize.prototype.$tag = 4;
function _M0DTP33wei4deng4core4Prop4Bold(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop4Bold.prototype.$tag = 5;
function _M0DTP33wei4deng4core4Prop5Color(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop5Color.prototype.$tag = 6;
function _M0DTP33wei4deng4core4Prop10Background(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop10Background.prototype.$tag = 7;
function _M0DTP33wei4deng4core4Prop11Placeholder(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop11Placeholder.prototype.$tag = 8;
function _M0DTP33wei4deng4core4Prop5Value(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop5Value.prototype.$tag = 9;
function _M0DTP33wei4deng4core4Prop12CornerRadius(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Prop12CornerRadius.prototype.$tag = 10;
function _M0TPB13StringBuilder(param0) {
  this.val = param0;
}
const _M0FPB12random__seed = () => {
  if (globalThis.crypto?.getRandomValues) {
    const array = new Uint32Array(1);
    globalThis.crypto.getRandomValues(array);
    return array[0] | 0; // Convert to signed 32
  } else {
    return Math.floor(Math.random() * 0x100000000) | 0; // Fallback to Math.random
  }
};
function _M0TPC16string10StringView(param0, param1, param2) {
  this.str = param0;
  this.start = param1;
  this.end = param2;
}
const _M0FPB19int__to__string__js = (x, radix) => {
  return x.toString(radix);
};
function _M0TPB4IterGUsRPB4JsonEE(param0, param1) {
  this.f = param0;
  this.size_hint = param1;
}
class $PanicError extends Error {}
function $panic() {
  throw new $PanicError();
}
function $oob() {
  throw new Error("Index out of bounds");
}
const _M0MPB7JSArray4push = (arr, val) => { arr.push(val); };
function $make_array_len_and_init(a, b) {
  const arr = new Array(a);
  arr.fill(b);
  return arr;
}
function _M0TPB3MapGsRPB4JsonE(param0, param1, param2, param3, param4, param5, param6) {
  this.entries = param0;
  this.size = param1;
  this.capacity = param2;
  this.capacity_mask = param3;
  this.grow_at = param4;
  this.head = param5;
  this.tail = param6;
}
function _M0TPB3MapGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(param0, param1, param2, param3, param4, param5, param6) {
  this.entries = param0;
  this.size = param1;
  this.capacity = param2;
  this.capacity_mask = param3;
  this.grow_at = param4;
  this.head = param5;
  this.tail = param6;
}
function _M0TPB5EntryGsRPB4JsonE(param0, param1, param2, param3, param4, param5) {
  this.prev = param0;
  this.next = param1;
  this.psl = param2;
  this.hash = param3;
  this.key = param4;
  this.value = param5;
}
function _M0TPB5EntryGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(param0, param1, param2, param3, param4, param5) {
  this.prev = param0;
  this.next = param1;
  this.psl = param2;
  this.hash = param3;
  this.key = param4;
  this.value = param5;
}
function _M0TPB8MutLocalGORPB5EntryGsRPB4JsonEE(param0) {
  this.val = param0;
}
function _M0TPB8MutLocalGiE(param0) {
  this.val = param0;
}
function _M0DTPB4Json4Null() {}
_M0DTPB4Json4Null.prototype.$tag = 0;
function _M0DTPB4Json4True() {}
_M0DTPB4Json4True.prototype.$tag = 1;
const _M0DTPB4Json4True__ = new _M0DTPB4Json4True();
function _M0DTPB4Json5False() {}
_M0DTPB4Json5False.prototype.$tag = 2;
const _M0DTPB4Json5False__ = new _M0DTPB4Json5False();
function _M0DTPB4Json6Number(param0, param1) {
  this._0 = param0;
  this._1 = param1;
}
_M0DTPB4Json6Number.prototype.$tag = 3;
function _M0DTPB4Json6String(param0) {
  this._0 = param0;
}
_M0DTPB4Json6String.prototype.$tag = 4;
function _M0DTPB4Json5Array(param0) {
  this._0 = param0;
}
_M0DTPB4Json5Array.prototype.$tag = 5;
function _M0DTPB4Json6Object(param0) {
  this._0 = param0;
}
_M0DTPB4Json6Object.prototype.$tag = 6;
const $reinterpret_view = new DataView(new ArrayBuffer(8));
function $i64_reinterpret_f64(a) {
  $reinterpret_view.setBigUint64(0, BigInt.asUintN(64, a), false);
  return $reinterpret_view.getFloat64(0, false);
}
const _M0MPB7JSArray3pop = (arr) => arr.pop();
function _M0DTPC14json10WriteFrame5Array(param0, param1) {
  this._0 = param0;
  this._1 = param1;
}
_M0DTPC14json10WriteFrame5Array.prototype.$tag = 0;
function _M0DTPC14json10WriteFrame6Object(param0, param1) {
  this._0 = param0;
  this._1 = param1;
}
_M0DTPC14json10WriteFrame6Object.prototype.$tag = 1;
function _M0TP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgE(param0, param1, param2, param3, param4, param5) {
  this.kind = param0;
  this.key = param1;
  this.props = param2;
  this.on = param3;
  this.text = param4;
  this.children = param5;
}
function _M0DTP33wei4deng4core4Kind6Column() {}
_M0DTP33wei4deng4core4Kind6Column.prototype.$tag = 0;
const _M0DTP33wei4deng4core4Kind6Column__ = new _M0DTP33wei4deng4core4Kind6Column();
function _M0DTP33wei4deng4core4Kind3Row() {}
_M0DTP33wei4deng4core4Kind3Row.prototype.$tag = 1;
const _M0DTP33wei4deng4core4Kind3Row__ = new _M0DTP33wei4deng4core4Kind3Row();
function _M0DTP33wei4deng4core4Kind6Scroll() {}
_M0DTP33wei4deng4core4Kind6Scroll.prototype.$tag = 2;
const _M0DTP33wei4deng4core4Kind6Scroll__ = new _M0DTP33wei4deng4core4Kind6Scroll();
function _M0DTP33wei4deng4core4Kind4Text() {}
_M0DTP33wei4deng4core4Kind4Text.prototype.$tag = 3;
const _M0DTP33wei4deng4core4Kind4Text__ = new _M0DTP33wei4deng4core4Kind4Text();
function _M0DTP33wei4deng4core4Kind6Button() {}
_M0DTP33wei4deng4core4Kind6Button.prototype.$tag = 4;
const _M0DTP33wei4deng4core4Kind6Button__ = new _M0DTP33wei4deng4core4Kind6Button();
function _M0DTP33wei4deng4core4Kind9TextInput() {}
_M0DTP33wei4deng4core4Kind9TextInput.prototype.$tag = 5;
const _M0DTP33wei4deng4core4Kind9TextInput__ = new _M0DTP33wei4deng4core4Kind9TextInput();
function _M0DTP33wei4deng4core4Kind5Image() {}
_M0DTP33wei4deng4core4Kind5Image.prototype.$tag = 6;
function _M0DTP33wei4deng4core4Kind6Spacer() {}
_M0DTP33wei4deng4core4Kind6Spacer.prototype.$tag = 7;
function _M0DTP33wei4deng4core4Kind6Custom(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Kind6Custom.prototype.$tag = 8;
function _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4None() {}
_M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4None.prototype.$tag = 0;
const _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4None__ = new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4None();
function _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4Some(param0) {
  this._0 = param0;
}
_M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4Some.prototype.$tag = 1;
function _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4None() {}
_M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4None.prototype.$tag = 0;
const _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4None__ = new _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4None();
function _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4Some(param0) {
  this._0 = param0;
}
_M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4Some.prototype.$tag = 1;
function _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4None() {}
_M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4None.prototype.$tag = 0;
const _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4None__ = new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4None();
function _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4Some(param0) {
  this._0 = param0;
}
_M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4Some.prototype.$tag = 1;
function _M0DTP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgE6Simple(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgE6Simple.prototype.$tag = 0;
function _M0DTP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgE4Text(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgE4Text.prototype.$tag = 1;
function _M0TP33wei4deng4core10ReconcilerGRP33wei4deng4demo7ChatMsgE(param0, param1, param2) {
  this.next_id = param0;
  this.handlers = param1;
  this.instances = param2;
}
function _M0TPB9ArrayViewGUiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEE(param0, param1, param2) {
  this.buf = param0;
  this.start = param1;
  this.end = param2;
}
function _M0TP33wei4deng4core7RuntimeGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(param0, param1, param2, param3, param4, param5) {
  this.model = param0;
  this.update = param1;
  this.view = param2;
  this.reconciler = param3;
  this.pending = param4;
  this.mount = param5;
}
function _M0DTP33wei4deng4core2Op6Create(param0, param1, param2, param3, param4, param5, param6, param7) {
  this._0 = param0;
  this._1 = param1;
  this._2 = param2;
  this._3 = param3;
  this._4 = param4;
  this._5 = param5;
  this._6 = param6;
  this._7 = param7;
}
_M0DTP33wei4deng4core2Op6Create.prototype.$tag = 0;
function _M0DTP33wei4deng4core2Op6Update(param0, param1, param2, param3) {
  this._0 = param0;
  this._1 = param1;
  this._2 = param2;
  this._3 = param3;
}
_M0DTP33wei4deng4core2Op6Update.prototype.$tag = 1;
function _M0DTP33wei4deng4core2Op6Remove(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core2Op6Remove.prototype.$tag = 2;
function _M0TP33wei4deng4core8InstanceGRP33wei4deng4demo7ChatMsgE(param0, param1, param2, param3) {
  this.id = param0;
  this.kind = param1;
  this.key = param2;
  this.children = param3;
}
function _M0TP33wei4deng4demo9ChatModel(param0, param1, param2) {
  this.messages = param0;
  this.draft = param1;
  this.next_id = param2;
}
function _M0DTP33wei4deng4demo7ChatMsg9EditDraft(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4demo7ChatMsg9EditDraft.prototype.$tag = 0;
function _M0DTP33wei4deng4demo7ChatMsg4Send() {}
_M0DTP33wei4deng4demo7ChatMsg4Send.prototype.$tag = 1;
const _M0DTP33wei4deng4demo7ChatMsg4Send__ = new _M0DTP33wei4deng4demo7ChatMsg4Send();
function _M0DTP33wei4deng4demo7ChatMsg7Receive(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4demo7ChatMsg7Receive.prototype.$tag = 2;
function _M0DTP33wei4deng4core4Size4Auto() {}
_M0DTP33wei4deng4core4Size4Auto.prototype.$tag = 0;
function _M0DTP33wei4deng4core4Size2Px(param0) {
  this._0 = param0;
}
_M0DTP33wei4deng4core4Size2Px.prototype.$tag = 1;
function _M0DTP33wei4deng4core4Size4Fill() {}
_M0DTP33wei4deng4core4Size4Fill.prototype.$tag = 2;
const _M0DTP33wei4deng4core4Size4Fill__ = new _M0DTP33wei4deng4core4Size4Fill();
function _M0TPB9ArrayViewGUsRPB4JsonEE(param0, param1, param2) {
  this.buf = param0;
  this.start = param1;
  this.end = param2;
}
const _M0FP092moonbitlang_2fcore_2fbuiltin_2fStringBuilder_24as_24_40moonbitlang_2fcore_2fbuiltin_2eLogger = { method_0: _M0IPB13StringBuilderPB6Logger13write__string, method_1: _M0IP016_24default__implPB6Logger16write__substringGRPB13StringBuilderE, method_2: _M0IPB13StringBuilderPB6Logger11write__view, method_3: _M0IPB13StringBuilderPB6Logger11write__char, method_4: _M0IP016_24default__implPB6Logger28write__string__interpolationGRPB13StringBuilderE, method_5: _M0IP016_24default__implPB6Logger5writeGRPB13StringBuilderE };
const _M0MPB4Iter4nextN6constrS9909GUsRPB4JsonEE = 0;
const _M0MPB4Iter4nextN6constrS9910GUsRPB4JsonEE = 0;
const _M0MPB4Iter3newN6constrS9917GUsRPB4JsonEE = 0;
const _M0MP33wei4deng4demo9ChatModel3newN6recordS19 = new _M0TP33wei4deng4demo7Message(1, "Lin", "早上好", false);
const _M0MP33wei4deng4demo9ChatModel3newN6recordS20 = new _M0TP33wei4deng4demo7Message(2, "me", "早，今天看地图新版?", true);
const _M0FP33wei4deng4demo6bubbleN6constrS21 = new _M0DTP33wei4deng4core4Prop8FontSize(11);
const _M0FP33wei4deng4demo6bubbleN6constrS22 = new _M0DTP33wei4deng4core4Prop5Color(9342611);
const _M0FP33wei4deng4demo6bubbleN6constrS23 = new _M0DTP33wei4deng4core4Prop8FontSize(15);
const _M0FP33wei4deng4demo6bubbleN6constrS24 = new _M0DTP33wei4deng4core4Prop7Padding(10);
const _M0FP33wei4deng4demo6bubbleN6constrS25 = new _M0DTP33wei4deng4core4Prop12CornerRadius(14);
const _M0FP33wei4deng4demo6bubbleN6constrS26 = new _M0DTP33wei4deng4core4Prop3Gap(2);
const _M0FP33wei4deng4demo10chat__viewN6constrS27 = new _M0DTP33wei4deng4core4Prop3Gap(8);
const _M0FP33wei4deng4demo10chat__viewN6constrS28 = new _M0DTP33wei4deng4core4Prop11Placeholder("消息");
const _M0FP33wei4deng4demo10chat__viewN6constrS29 = new _M0DTP33wei4deng4core4Prop3Gap(8);
const _M0FP33wei4deng4demo10chat__viewN6constrS30 = new _M0DTP33wei4deng4core4Prop7Padding(8);
const _M0FPB4seed = _M0FPB12random__seed();
const _M0FP33wei4deng3web13chat__runtime = _M0MP33wei4deng4core7Runtime11new_2einnerGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(_M0MP33wei4deng4demo9ChatModel3new(), _M0FP33wei4deng4demo12chat__update, _M0FP33wei4deng4demo10chat__view, 0);
function _M0FPB13consume4__acc(acc, input) {
  const _p = (acc >>> 0) + ((Math.imul(input, -1028477379) | 0) >>> 0) | 0;
  const _p$2 = 17;
  return Math.imul(_p << _p$2 | (_p >>> (32 - _p$2 | 0) | 0), 668265263) | 0;
}
function _M0MPB13StringBuilder13write__objectGdE(self, obj) {
  _M0IP016_24default__implPB4Show6outputGdE(obj, { self: self, method_table: _M0FP092moonbitlang_2fcore_2fbuiltin_2fStringBuilder_24as_24_40moonbitlang_2fcore_2fbuiltin_2eLogger });
}
function _M0MPB13StringBuilder21StringBuilder_2einner(size_hint) {
  return new _M0TPB13StringBuilder("");
}
function _M0IPB13StringBuilderPB6Logger11write__char(self, ch) {
  self.val = `${self.val}${String.fromCodePoint(ch)}`;
}
function _M0IPB13StringBuilderPB6Logger13write__string(self, str) {
  self.val = `${self.val}${str}`;
}
function _M0MPC14byte4Byte7to__hexN14to__hex__digitS4038(i) {
  if (i < 10) {
    const _p = 48;
    const _p$2 = (i + _p | 0) & 255;
    return _p$2;
  } else {
    const _p = 97;
    const _p$2 = (i + _p | 0) & 255;
    const _p$3 = 10;
    const _p$4 = (_p$2 - _p$3 | 0) & 255;
    return _p$4;
  }
}
function _M0MPC14byte4Byte7to__hex(b) {
  const _self = _M0MPB13StringBuilder21StringBuilder_2einner(0);
  const _p = 16;
  _M0IPB13StringBuilderPB6Logger11write__char(_self, _M0MPC14byte4Byte7to__hexN14to__hex__digitS4038((b / _p | 0) & 255));
  const _p$2 = 16;
  _M0IPB13StringBuilderPB6Logger11write__char(_self, _M0MPC14byte4Byte7to__hexN14to__hex__digitS4038((b % _p$2 | 0) & 255));
  const _p$3 = _self;
  return _p$3.val;
}
function _M0FPB14avalanche__acc(acc) {
  let acc$2 = acc;
  acc$2 = acc$2 ^ (acc$2 >>> 15 | 0);
  acc$2 = Math.imul(acc$2, -2048144777) | 0;
  acc$2 = acc$2 ^ (acc$2 >>> 13 | 0);
  acc$2 = Math.imul(acc$2, -1028477379) | 0;
  acc$2 = acc$2 ^ (acc$2 >>> 16 | 0);
  return acc$2;
}
function _M0FPB13finalize__acc(acc) {
  return _M0FPB14avalanche__acc(acc);
}
function _M0IP016_24default__implPB6Logger28write__string__interpolationGRPB13StringBuilderE(self, show) {
  show.method_table.method_0(show.self, { self: self, method_table: _M0FP092moonbitlang_2fcore_2fbuiltin_2fStringBuilder_24as_24_40moonbitlang_2fcore_2fbuiltin_2eLogger });
}
function _M0IP016_24default__implPB6Logger5writeGRPB13StringBuilderE(self, show) {
  show.method_table.method_0(show.self, { self: self, method_table: _M0FP092moonbitlang_2fcore_2fbuiltin_2fStringBuilder_24as_24_40moonbitlang_2fcore_2fbuiltin_2eLogger });
}
function _M0MPC16string6String21clamped__view_2einner(self, start, end) {
  const len = self.length;
  let lo = start < 0 ? 0 : start > len ? len : start;
  let hi;
  if (end === undefined) {
    hi = len;
  } else {
    const _Some = end;
    const _e = _Some;
    hi = _e < 0 ? 0 : _e > len ? len : _e;
  }
  let _tmp;
  if (lo > 0) {
    let _tmp$2;
    if (lo < len) {
      let _tmp$3;
      const _p = self.charCodeAt(lo);
      if (_p >= 56320 && _p <= 57343) {
        const _p$2 = self.charCodeAt(lo - 1 | 0);
        _tmp$3 = _p$2 >= 55296 && _p$2 <= 56319;
      } else {
        _tmp$3 = false;
      }
      _tmp$2 = _tmp$3;
    } else {
      _tmp$2 = false;
    }
    _tmp = _tmp$2;
  } else {
    _tmp = false;
  }
  if (_tmp) {
    lo = lo + 1 | 0;
  }
  let _tmp$2;
  if (hi > 0) {
    let _tmp$3;
    if (hi < len) {
      let _tmp$4;
      const _p = self.charCodeAt(hi);
      if (_p >= 56320 && _p <= 57343) {
        const _p$2 = self.charCodeAt(hi - 1 | 0);
        _tmp$4 = _p$2 >= 55296 && _p$2 <= 56319;
      } else {
        _tmp$4 = false;
      }
      _tmp$3 = _tmp$4;
    } else {
      _tmp$3 = false;
    }
    _tmp$2 = _tmp$3;
  } else {
    _tmp$2 = false;
  }
  if (_tmp$2) {
    hi = hi - 1 | 0;
  }
  return lo >= hi ? new _M0TPC16string10StringView(self, lo, lo) : new _M0TPC16string10StringView(self, lo, hi);
}
function _M0IP016_24default__implPB6Logger16write__substringGRPB13StringBuilderE(self, value, start, len) {
  _M0IPB13StringBuilderPB6Logger11write__view(self, _M0MPC16string6String21clamped__view_2einner(value, start, start + len | 0));
}
function _M0IP016_24default__implPB4Show6outputGdE(self, logger) {
  logger.method_table.method_0(logger.self, _M0IPC16double6DoublePB4Show10to__string(self));
}
function _M0MPB4Iter4nextGUsRPB4JsonEE(self) {
  const _func = self.f;
  const result = _func();
  const _bind = self.size_hint;
  if (result === undefined) {
    self.size_hint = _M0MPB4Iter4nextN6constrS9910GUsRPB4JsonEE;
  } else {
    if (_bind === undefined) {
    } else {
      const _Some = _bind;
      const _n = _Some;
      self.size_hint = _n > 0 ? _n - 1 | 0 : _M0MPB4Iter4nextN6constrS9909GUsRPB4JsonEE;
    }
  }
  return result;
}
function _M0MPC13int3Int18to__string_2einner(self, radix) {
  return _M0FPB19int__to__string__js(self, radix);
}
function _M0MPB4Iter3newGUsRPB4JsonEE(f, size_hint) {
  let size_hint$2;
  if (size_hint === undefined) {
    size_hint$2 = undefined;
  } else {
    const _Some = size_hint;
    const _n = _Some;
    size_hint$2 = _n > 0 ? _n : _M0MPB4Iter3newN6constrS9917GUsRPB4JsonEE;
  }
  return new _M0TPB4IterGUsRPB4JsonEE(f, size_hint$2);
}
function _M0MPC16string10StringView9to__owned(self) {
  return self.str.substring(self.start, self.end);
}
function _M0IPB13StringBuilderPB6Logger11write__view(self, str) {
  self.val = `${self.val}${_M0MPC16string10StringView9to__owned(str)}`;
}
function _M0MPC16string6String6repeat(self, n) {
  if (n < 0) {
    return $panic();
  } else {
    if (n === 0) {
      return "";
    } else {
      if (n === 1) {
        return self;
      } else {
        const len = self.length;
        const total = Math.imul(len, n) | 0;
        if (len === 0 || (total / n | 0) === len) {
          const buf = _M0MPB13StringBuilder21StringBuilder_2einner(total);
          const str = self;
          let _tmp = 0;
          while (true) {
            const _ = _tmp;
            if (_ < n) {
              _M0IPB13StringBuilderPB6Logger13write__string(buf, str);
              _tmp = _ + 1 | 0;
              continue;
            } else {
              break;
            }
          }
          return buf.val;
        } else {
          return $panic();
        }
      }
    }
  }
}
function _M0MPC15array5Array4pushGRPC14json10WriteFrameE(self, value) {
  _M0MPB7JSArray4push(self, value);
}
function _M0MPC13int3Int20next__power__of__two(self) {
  if (self >= 0) {
    if (self <= 1) {
      return 1;
    }
    if (self > 1073741824) {
      return 1073741824;
    }
    return (2147483647 >> (Math.clz32(self - 1 | 0) - 1 | 0)) + 1 | 0;
  } else {
    return $panic();
  }
}
function _M0FPB8new__mapGsRPB4JsonE(capacity) {
  const capacity$2 = _M0MPC13int3Int20next__power__of__two(capacity);
  const _bind = capacity$2 - 1 | 0;
  const _bind$2 = (Math.imul(capacity$2, 13) | 0) / 16 | 0;
  const _bind$3 = $make_array_len_and_init(capacity$2, undefined);
  const _bind$4 = undefined;
  return new _M0TPB3MapGsRPB4JsonE(_bind$3, 0, capacity$2, _bind, _bind$2, _bind$4, -1);
}
function _M0FPB8new__mapGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(capacity) {
  const capacity$2 = _M0MPC13int3Int20next__power__of__two(capacity);
  const _bind = capacity$2 - 1 | 0;
  const _bind$2 = (Math.imul(capacity$2, 13) | 0) / 16 | 0;
  const _bind$3 = $make_array_len_and_init(capacity$2, undefined);
  const _bind$4 = undefined;
  return new _M0TPB3MapGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(_bind$3, 0, capacity$2, _bind, _bind$2, _bind$4, -1);
}
function _M0FPB21capacity__for__length(length) {
  let capacity = _M0MPC13int3Int20next__power__of__two(length);
  const _p = capacity;
  if (length > ((Math.imul(_p, 13) | 0) / 16 | 0)) {
    capacity = Math.imul(capacity, 2) | 0;
  }
  return capacity;
}
function _M0MPB3Map20add__entry__to__tailGsRPB4JsonE(self, idx, entry) {
  const _bind = self.tail;
  if (_bind === -1) {
    self.head = entry;
  } else {
    const _tmp = self.entries;
    const _p = _bind >>> 0 < _tmp.length ? _tmp[_bind] : $oob();
    let _tmp$2;
    if (_p === undefined) {
      _tmp$2 = $panic();
    } else {
      const _p$2 = _p;
      _tmp$2 = _p$2;
    }
    _tmp$2.next = entry;
  }
  self.tail = idx;
  self.entries[idx] = entry;
  self.size = self.size + 1 | 0;
}
function _M0MPB3Map20add__entry__to__tailGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, idx, entry) {
  const _bind = self.tail;
  if (_bind === -1) {
    self.head = entry;
  } else {
    const _tmp = self.entries;
    const _p = _bind >>> 0 < _tmp.length ? _tmp[_bind] : $oob();
    let _tmp$2;
    if (_p === undefined) {
      _tmp$2 = $panic();
    } else {
      const _p$2 = _p;
      _tmp$2 = _p$2;
    }
    _tmp$2.next = entry;
  }
  self.tail = idx;
  self.entries[idx] = entry;
  self.size = self.size + 1 | 0;
}
function _M0MPB3Map10set__entryGsRPB4JsonE(self, entry, new_idx) {
  const _bind = entry.next;
  if (_bind === undefined) {
    self.tail = new_idx;
  } else {
    const _Some = _bind;
    const _next = _Some;
    _next.prev = new_idx;
  }
  self.entries[new_idx] = entry;
}
function _M0MPB3Map10set__entryGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, entry, new_idx) {
  const _bind = entry.next;
  if (_bind === undefined) {
    self.tail = new_idx;
  } else {
    const _Some = _bind;
    const _next = _Some;
    _next.prev = new_idx;
  }
  self.entries[new_idx] = entry;
}
function _M0MPB3Map10push__awayGsRPB4JsonE(self, idx, entry) {
  let _tmp = entry.psl + 1 | 0;
  let _tmp$2 = idx + 1 & self.capacity_mask;
  let _tmp$3 = entry;
  while (true) {
    const psl = _tmp;
    const idx$2 = _tmp$2;
    const entry$2 = _tmp$3;
    const _bind = self.entries[idx$2];
    if (_bind === undefined) {
      entry$2.psl = psl;
      _M0MPB3Map10set__entryGsRPB4JsonE(self, entry$2, idx$2);
      return;
    } else {
      const _Some = _bind;
      const _curr_entry = _Some;
      if (psl > _curr_entry.psl) {
        entry$2.psl = psl;
        _M0MPB3Map10set__entryGsRPB4JsonE(self, entry$2, idx$2);
        _tmp = _curr_entry.psl + 1 | 0;
        _tmp$2 = idx$2 + 1 & self.capacity_mask;
        _tmp$3 = _curr_entry;
        continue;
      } else {
        _tmp = psl + 1 | 0;
        _tmp$2 = idx$2 + 1 & self.capacity_mask;
        continue;
      }
    }
  }
}
function _M0MPB3Map10push__awayGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, idx, entry) {
  let _tmp = entry.psl + 1 | 0;
  let _tmp$2 = idx + 1 & self.capacity_mask;
  let _tmp$3 = entry;
  while (true) {
    const psl = _tmp;
    const idx$2 = _tmp$2;
    const entry$2 = _tmp$3;
    const _bind = self.entries[idx$2];
    if (_bind === undefined) {
      entry$2.psl = psl;
      _M0MPB3Map10set__entryGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, entry$2, idx$2);
      return;
    } else {
      const _Some = _bind;
      const _curr_entry = _Some;
      if (psl > _curr_entry.psl) {
        entry$2.psl = psl;
        _M0MPB3Map10set__entryGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, entry$2, idx$2);
        _tmp = _curr_entry.psl + 1 | 0;
        _tmp$2 = idx$2 + 1 & self.capacity_mask;
        _tmp$3 = _curr_entry;
        continue;
      } else {
        _tmp = psl + 1 | 0;
        _tmp$2 = idx$2 + 1 & self.capacity_mask;
        continue;
      }
    }
  }
}
function _M0MPB3Map20rehash__place__entryGsRPB4JsonE(self, outer) {
  const hash = outer.hash;
  let _tmp = 0;
  let _tmp$2 = hash & self.capacity_mask;
  while (true) {
    const psl = _tmp;
    const idx = _tmp$2;
    const _bind = self.entries[idx];
    if (_bind === undefined) {
      outer.psl = psl;
      outer.prev = self.tail;
      _M0MPB3Map20add__entry__to__tailGsRPB4JsonE(self, idx, outer);
      return undefined;
    } else {
      const _Some = _bind;
      const _curr = _Some;
      if (psl > _curr.psl) {
        _M0MPB3Map10push__awayGsRPB4JsonE(self, idx, _curr);
        outer.psl = psl;
        outer.prev = self.tail;
        _M0MPB3Map20add__entry__to__tailGsRPB4JsonE(self, idx, outer);
        return undefined;
      } else {
        _tmp = psl + 1 | 0;
        _tmp$2 = idx + 1 & self.capacity_mask;
        continue;
      }
    }
  }
}
function _M0MPB3Map20rehash__place__entryGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, outer) {
  const hash = outer.hash;
  let _tmp = 0;
  let _tmp$2 = hash & self.capacity_mask;
  while (true) {
    const psl = _tmp;
    const idx = _tmp$2;
    const _bind = self.entries[idx];
    if (_bind === undefined) {
      outer.psl = psl;
      outer.prev = self.tail;
      _M0MPB3Map20add__entry__to__tailGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, idx, outer);
      return undefined;
    } else {
      const _Some = _bind;
      const _curr = _Some;
      if (psl > _curr.psl) {
        _M0MPB3Map10push__awayGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, idx, _curr);
        outer.psl = psl;
        outer.prev = self.tail;
        _M0MPB3Map20add__entry__to__tailGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, idx, outer);
        return undefined;
      } else {
        _tmp = psl + 1 | 0;
        _tmp$2 = idx + 1 & self.capacity_mask;
        continue;
      }
    }
  }
}
function _M0MPB3Map4growGsRPB4JsonE(self) {
  const old_head = self.head;
  const new_capacity = self.capacity << 1;
  self.entries = $make_array_len_and_init(new_capacity, undefined);
  self.capacity = new_capacity;
  self.capacity_mask = new_capacity - 1 | 0;
  const _p = self.capacity;
  self.grow_at = (Math.imul(_p, 13) | 0) / 16 | 0;
  self.size = 0;
  self.head = undefined;
  self.tail = -1;
  let _tmp = old_head;
  while (true) {
    const x = _tmp;
    if (x === undefined) {
      return;
    } else {
      const _Some = x;
      const _e = _Some;
      const next_in_chain = _e.next;
      _e.next = undefined;
      _M0MPB3Map20rehash__place__entryGsRPB4JsonE(self, _e);
      _tmp = next_in_chain;
      continue;
    }
  }
}
function _M0MPB3Map4growGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self) {
  const old_head = self.head;
  const new_capacity = self.capacity << 1;
  self.entries = $make_array_len_and_init(new_capacity, undefined);
  self.capacity = new_capacity;
  self.capacity_mask = new_capacity - 1 | 0;
  const _p = self.capacity;
  self.grow_at = (Math.imul(_p, 13) | 0) / 16 | 0;
  self.size = 0;
  self.head = undefined;
  self.tail = -1;
  let _tmp = old_head;
  while (true) {
    const x = _tmp;
    if (x === undefined) {
      return;
    } else {
      const _Some = x;
      const _e = _Some;
      const next_in_chain = _e.next;
      _e.next = undefined;
      _M0MPB3Map20rehash__place__entryGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, _e);
      _tmp = next_in_chain;
      continue;
    }
  }
}
function _M0MPB3Map15set__with__hashGsRPB4JsonE(self, key, value, hash) {
  let _tmp = 0;
  let _tmp$2 = hash & self.capacity_mask;
  while (true) {
    const psl = _tmp;
    const idx = _tmp$2;
    const _bind = self.entries[idx];
    if (_bind === undefined) {
      if (self.size >= self.grow_at) {
        _M0MPB3Map4growGsRPB4JsonE(self);
        _tmp = 0;
        _tmp$2 = hash & self.capacity_mask;
        continue;
      }
      const _bind$2 = self.tail;
      const _bind$3 = undefined;
      const entry = new _M0TPB5EntryGsRPB4JsonE(_bind$2, _bind$3, psl, hash, key, value);
      _M0MPB3Map20add__entry__to__tailGsRPB4JsonE(self, idx, entry);
      return undefined;
    } else {
      const _Some = _bind;
      const _curr_entry = _Some;
      if (_curr_entry.hash === hash && _curr_entry.key === key) {
        _curr_entry.value = value;
        return undefined;
      }
      if (psl > _curr_entry.psl) {
        if (self.size >= self.grow_at) {
          _M0MPB3Map4growGsRPB4JsonE(self);
          _tmp = 0;
          _tmp$2 = hash & self.capacity_mask;
          continue;
        }
        _M0MPB3Map10push__awayGsRPB4JsonE(self, idx, _curr_entry);
        const _bind$2 = self.tail;
        const _bind$3 = undefined;
        const entry = new _M0TPB5EntryGsRPB4JsonE(_bind$2, _bind$3, psl, hash, key, value);
        _M0MPB3Map20add__entry__to__tailGsRPB4JsonE(self, idx, entry);
        return undefined;
      }
      _tmp = psl + 1 | 0;
      _tmp$2 = idx + 1 & self.capacity_mask;
      continue;
    }
  }
}
function _M0MPB3Map15set__with__hashGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, key, value, hash) {
  let _tmp = 0;
  let _tmp$2 = hash & self.capacity_mask;
  while (true) {
    const psl = _tmp;
    const idx = _tmp$2;
    const _bind = self.entries[idx];
    if (_bind === undefined) {
      if (self.size >= self.grow_at) {
        _M0MPB3Map4growGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self);
        _tmp = 0;
        _tmp$2 = hash & self.capacity_mask;
        continue;
      }
      const _bind$2 = self.tail;
      const _bind$3 = undefined;
      const entry = new _M0TPB5EntryGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(_bind$2, _bind$3, psl, hash, key, value);
      _M0MPB3Map20add__entry__to__tailGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, idx, entry);
      return undefined;
    } else {
      const _Some = _bind;
      const _curr_entry = _Some;
      if (_curr_entry.hash === hash && _curr_entry.key === key) {
        _curr_entry.value = value;
        return undefined;
      }
      if (psl > _curr_entry.psl) {
        if (self.size >= self.grow_at) {
          _M0MPB3Map4growGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self);
          _tmp = 0;
          _tmp$2 = hash & self.capacity_mask;
          continue;
        }
        _M0MPB3Map10push__awayGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, idx, _curr_entry);
        const _bind$2 = self.tail;
        const _bind$3 = undefined;
        const entry = new _M0TPB5EntryGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(_bind$2, _bind$3, psl, hash, key, value);
        _M0MPB3Map20add__entry__to__tailGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, idx, entry);
        return undefined;
      }
      _tmp = psl + 1 | 0;
      _tmp$2 = idx + 1 & self.capacity_mask;
      continue;
    }
  }
}
function _M0MPB3Map3setGsRPB4JsonE(self, key, value) {
  _M0MPB3Map15set__with__hashGsRPB4JsonE(self, key, value, _M0IPC16string6StringPB4Hash4hash(key));
}
function _M0MPB3Map3setGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, key, value) {
  _M0MPB3Map15set__with__hashGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, key, value, _M0IPC13int3IntPB4Hash4hash(key));
}
function _M0MPB3Map3MapGsRPB4JsonE(arr, capacity) {
  const length = arr.end - arr.start | 0;
  let capacity$2;
  if (capacity === undefined) {
    capacity$2 = length === 0 ? 8 : _M0FPB21capacity__for__length(length);
  } else {
    const _Some = capacity;
    const _capacity = _Some;
    const _p = _M0FPB21capacity__for__length(length);
    capacity$2 = _capacity > _p ? _capacity : _p;
  }
  const m = _M0FPB8new__mapGsRPB4JsonE(capacity$2);
  const _bind = arr.end - arr.start | 0;
  let _tmp = 0;
  while (true) {
    const _ = _tmp;
    if (_ < _bind) {
      const e = arr.buf[arr.start + _ | 0];
      _M0MPB3Map3setGsRPB4JsonE(m, e._0, e._1);
      _tmp = _ + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  return m;
}
function _M0MPB3Map3MapGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(arr, capacity) {
  const length = arr.end - arr.start | 0;
  let capacity$2;
  if (capacity === undefined) {
    capacity$2 = length === 0 ? 8 : _M0FPB21capacity__for__length(length);
  } else {
    const _Some = capacity;
    const _capacity = _Some;
    const _p = _M0FPB21capacity__for__length(length);
    capacity$2 = _capacity > _p ? _capacity : _p;
  }
  const m = _M0FPB8new__mapGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(capacity$2);
  const _bind = arr.end - arr.start | 0;
  let _tmp = 0;
  while (true) {
    const _ = _tmp;
    if (_ < _bind) {
      const e = arr.buf[arr.start + _ | 0];
      _M0MPB3Map3setGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(m, e._0, e._1);
      _tmp = _ + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  return m;
}
function _M0MPB3Map3getGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self, key) {
  const hash = _M0IPC13int3IntPB4Hash4hash(key);
  let _tmp = 0;
  let _tmp$2 = hash & self.capacity_mask;
  while (true) {
    const i = _tmp;
    const idx = _tmp$2;
    const _bind = self.entries[idx];
    if (_bind === undefined) {
      return undefined;
    } else {
      const _Some = _bind;
      const _entry = _Some;
      if (_entry.hash === hash && _entry.key === key) {
        return _entry.value;
      }
      if (i > _entry.psl) {
        return undefined;
      }
      _tmp = i + 1 | 0;
      _tmp$2 = idx + 1 & self.capacity_mask;
      continue;
    }
  }
}
function _M0MPB3Map4iterGsRPB4JsonE(self) {
  const curr_entry = new _M0TPB8MutLocalGORPB5EntryGsRPB4JsonEE(self.head);
  const len = self.size;
  const remaining = new _M0TPB8MutLocalGiE(len);
  return _M0MPB4Iter3newGUsRPB4JsonEE(() => {
    _L: {
      if (remaining.val > 0) {
        const _bind = curr_entry.val;
        if (_bind === undefined) {
          break _L;
        } else {
          const _Some = _bind;
          const _x = _Some;
          const _key = _x.key;
          const _value = _x.value;
          const _next = _x.next;
          curr_entry.val = _next;
          remaining.val = remaining.val - 1 | 0;
          return { _0: _key, _1: _value };
        }
      } else {
        break _L;
      }
    }
    return undefined;
  }, len);
}
function _M0IPC14bool4BoolPB6ToJson8to__json(self) {
  if (self) {
    const _p = true;
    return _p ? _M0DTPB4Json4True__ : _M0DTPB4Json5False__;
  } else {
    const _p = false;
    return _p ? _M0DTPB4Json4True__ : _M0DTPB4Json5False__;
  }
}
function _M0IPC13int3IntPB6ToJson8to__json(self) {
  const _p = self + 0;
  const _p$2 = undefined;
  return new _M0DTPB4Json6Number(_p, _p$2);
}
function _M0IPC16double6DoublePB6ToJson8to__json(self) {
  if (self !== self) {
    const _p = "NaN";
    return new _M0DTPB4Json6String(_p);
  } else {
    if (self > $i64_reinterpret_f64(9218868437227405311n)) {
      const _p = "Infinity";
      return new _M0DTPB4Json6String(_p);
    } else {
      if (self < $i64_reinterpret_f64(18442240474082181119n)) {
        const _p = "-Infinity";
        return new _M0DTPB4Json6String(_p);
      } else {
        const _p = undefined;
        return new _M0DTPB4Json6Number(self, _p);
      }
    }
  }
}
function _M0IPC16string6StringPB4Hash4hash(self) {
  let acc = (_M0FPB4seed >>> 0) + (374761393 >>> 0) | 0;
  const _bind = self.length;
  let _tmp = 0;
  while (true) {
    const i = _tmp;
    if (i < _bind) {
      acc = (acc >>> 0) + (4 >>> 0) | 0;
      const v = self.charCodeAt(i);
      acc = _M0FPB13consume4__acc(acc, v);
      _tmp = i + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  return _M0FPB13finalize__acc(acc);
}
function _M0IPC13int3IntPB4Hash4hash(self) {
  const acc = (((_M0FPB4seed >>> 0) + (374761393 >>> 0) | 0) >>> 0) + (4 >>> 0) | 0;
  return _M0FPB13finalize__acc(_M0FPB13consume4__acc(acc, self));
}
function _M0IPC16double6DoublePB4Show10to__string(self) {
  return String(self);
}
function _M0MPC15array5Array11unsafe__popGRPC14json10WriteFrameE(self) {
  return _M0MPB7JSArray3pop(self);
}
function _M0MPC15array5Array3popGRPC14json10WriteFrameE(self) {
  if (self.length === 0) {
    return undefined;
  } else {
    const v = _M0MPC15array5Array11unsafe__popGRPC14json10WriteFrameE(self);
    return v;
  }
}
function _M0MPC15array5Array2atGRPB4JsonE(self, index) {
  const len = self.length;
  return index >= 0 && index < len ? self[index] : $panic();
}
function _M0FPC14json20need__escape__scalar(str, escape_slash, start, end) {
  let _tmp = start;
  while (true) {
    const i = _tmp;
    if (i < end) {
      const code = str.charCodeAt(i);
      let _tmp$2;
      const _p = 34;
      if (code === _p) {
        _tmp$2 = true;
      } else {
        let _tmp$3;
        const _p$2 = 92;
        if (code === _p$2) {
          _tmp$3 = true;
        } else {
          let _tmp$4;
          if (code < 32) {
            _tmp$4 = true;
          } else {
            let _tmp$5;
            if (escape_slash) {
              const _p$3 = 47;
              _tmp$5 = code === _p$3;
            } else {
              _tmp$5 = false;
            }
            _tmp$4 = _tmp$5;
          }
          _tmp$3 = _tmp$4;
        }
        _tmp$2 = _tmp$3;
      }
      if (_tmp$2) {
        return true;
      }
      _tmp = i + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  return false;
}
function _M0FPC14json12need__escape(str, escape_slash) {
  return _M0FPC14json20need__escape__scalar(str, escape_slash, 0, str.length);
}
function _M0FPC14json14write__escaped(buf, str, escape_slash) {
  if (!_M0FPC14json12need__escape(str, escape_slash)) {
    _M0IPB13StringBuilderPB6Logger13write__string(buf, str);
    return undefined;
  }
  const _bind = str.length;
  let _tmp = 0;
  while (true) {
    const _ = _tmp;
    if (_ < _bind) {
      const code = str.charCodeAt(_);
      switch (code) {
        case 34: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "\\\"");
          break;
        }
        case 92: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "\\\\");
          break;
        }
        case 47: {
          if (escape_slash) {
            _M0IPB13StringBuilderPB6Logger13write__string(buf, "\\/");
          } else {
            _M0IPB13StringBuilderPB6Logger11write__char(buf, 47);
          }
          break;
        }
        case 10: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "\\n");
          break;
        }
        case 13: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "\\r");
          break;
        }
        case 8: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "\\b");
          break;
        }
        case 9: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "\\t");
          break;
        }
        case 12: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "\\f");
          break;
        }
        default: {
          if (code < 32) {
            _M0IPB13StringBuilderPB6Logger13write__string(buf, "\\u00");
            _M0IPB13StringBuilderPB6Logger13write__string(buf, _M0MPC14byte4Byte7to__hex(code & 255));
          } else {
            _M0IPB13StringBuilderPB6Logger11write__char(buf, code);
          }
        }
      }
      _tmp = _ + 1 | 0;
      continue;
    } else {
      return;
    }
  }
}
function _M0FPC14json13write__indent(buf, cache, level, indent) {
  while (true) {
    if (cache.length <= level) {
      if (cache.length >= 1) {
        const _last = cache[cache.length - 1 | 0];
        _M0MPC15array5Array4pushGRPC14json10WriteFrameE(cache, `${_last}${_M0MPC16string6String6repeat(" ", indent)}`);
      } else {
        _M0MPC15array5Array4pushGRPC14json10WriteFrameE(cache, "\n");
      }
      continue;
    } else {
      break;
    }
  }
  _M0IPB13StringBuilderPB6Logger13write__string(buf, _M0MPC15array5Array2atGRPB4JsonE(cache, level));
}
function _M0MPC14json4Json17stringify_2einner(self, escape_slash, indent, replacer) {
  const buf = _M0MPB13StringBuilder21StringBuilder_2einner(0);
  const indent_cache = [];
  const stack = [];
  let depth = 0;
  let _tmp = self;
  while (true) {
    const x = _tmp;
    if (x === undefined) {
      if (stack.length === 0) {
        break;
      } else {
        const _x = stack[stack.length - 1 | 0];
        if (_x.$tag === 0) {
          const _Array = _x;
          const _arr = _Array._0;
          const _i = _Array._1;
          if (_i < _arr.length) {
            const element = _M0MPC15array5Array2atGRPB4JsonE(_arr, _i);
            _Array._1 = _i + 1 | 0;
            if (_i > 0) {
              _M0IPB13StringBuilderPB6Logger11write__char(buf, 44);
              if (indent > 0) {
                _M0FPC14json13write__indent(buf, indent_cache, depth, indent);
              }
            }
            _tmp = element;
            continue;
          } else {
            depth = depth - 1 | 0;
            _M0MPC15array5Array3popGRPC14json10WriteFrameE(stack);
            if (indent > 0) {
              _M0FPC14json13write__indent(buf, indent_cache, depth, indent);
            }
            _M0IPB13StringBuilderPB6Logger11write__char(buf, 93);
            _tmp = undefined;
            continue;
          }
        } else {
          const _Object = _x;
          const _iterator = _Object._0;
          const _first = _Object._1;
          const _bind = _M0MPB4Iter4nextGUsRPB4JsonEE(_iterator);
          if (_bind === undefined) {
            depth = depth - 1 | 0;
            _M0MPC15array5Array3popGRPC14json10WriteFrameE(stack);
            if (indent > 0) {
              _M0FPC14json13write__indent(buf, indent_cache, depth, indent);
            }
            _M0IPB13StringBuilderPB6Logger11write__char(buf, 125);
            _tmp = undefined;
            continue;
          } else {
            const _Some = _bind;
            const _x$2 = _Some;
            const _k = _x$2._0;
            const _v = _x$2._1;
            let v2 = _v;
            if (replacer === undefined) {
            } else {
              const _Some$2 = replacer;
              const _replacer = _Some$2;
              const _func = _replacer.f;
              const _bind$2 = _func(_k, _v);
              if (_bind$2 === undefined) {
                _tmp = undefined;
                continue;
              } else {
                const _Some$3 = _bind$2;
                const _v$2 = _Some$3;
                v2 = _v$2;
              }
            }
            if (!_first) {
              _M0IPB13StringBuilderPB6Logger11write__char(buf, 44);
              if (indent > 0) {
                _M0FPC14json13write__indent(buf, indent_cache, depth, indent);
              }
            }
            _M0IPB13StringBuilderPB6Logger11write__char(buf, 34);
            _M0FPC14json14write__escaped(buf, _k, escape_slash);
            _M0IPB13StringBuilderPB6Logger11write__char(buf, 34);
            _M0IPB13StringBuilderPB6Logger11write__char(buf, 58);
            if (indent > 0) {
              _M0IPB13StringBuilderPB6Logger11write__char(buf, 32);
            }
            _Object._1 = false;
            _tmp = v2;
            continue;
          }
        }
      }
    } else {
      const _Some = x;
      const _value = _Some;
      switch (_value.$tag) {
        case 6: {
          const _Object = _value;
          const _members = _Object._0;
          if (_members.size === 0) {
            _M0IPB13StringBuilderPB6Logger13write__string(buf, "{}");
          } else {
            depth = depth + 1 | 0;
            _M0IPB13StringBuilderPB6Logger11write__char(buf, 123);
            if (indent > 0) {
              _M0FPC14json13write__indent(buf, indent_cache, depth, indent);
            }
            _M0MPC15array5Array4pushGRPC14json10WriteFrameE(stack, new _M0DTPC14json10WriteFrame6Object(_M0MPB3Map4iterGsRPB4JsonE(_members), true));
          }
          break;
        }
        case 5: {
          const _Array = _value;
          const _arr = _Array._0;
          if (_arr.length === 0) {
            _M0IPB13StringBuilderPB6Logger13write__string(buf, "[]");
          } else {
            depth = depth + 1 | 0;
            _M0IPB13StringBuilderPB6Logger11write__char(buf, 91);
            if (indent > 0) {
              _M0FPC14json13write__indent(buf, indent_cache, depth, indent);
            }
            _M0MPC15array5Array4pushGRPC14json10WriteFrameE(stack, new _M0DTPC14json10WriteFrame5Array(_arr, 0));
          }
          break;
        }
        case 4: {
          const _String = _value;
          const _s = _String._0;
          _M0IPB13StringBuilderPB6Logger11write__char(buf, 34);
          _M0FPC14json14write__escaped(buf, _s, escape_slash);
          _M0IPB13StringBuilderPB6Logger11write__char(buf, 34);
          break;
        }
        case 3: {
          const _Number = _value;
          const _n = _Number._0;
          const _repr = _Number._1;
          if (_repr === undefined) {
            _M0MPB13StringBuilder13write__objectGdE(buf, _n);
          } else {
            const _Some$2 = _repr;
            const _r = _Some$2;
            _M0IPB13StringBuilderPB6Logger13write__string(buf, _r);
          }
          break;
        }
        case 1: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "true");
          break;
        }
        case 2: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "false");
          break;
        }
        default: {
          _M0IPB13StringBuilderPB6Logger13write__string(buf, "null");
        }
      }
      _tmp = undefined;
      continue;
    }
  }
  return buf.val;
}
function _M0IP33wei4deng4core4KindPB2Eq5equal(_x_142, _x_143) {
  switch (_x_142.$tag) {
    case 0: {
      if (_x_143.$tag === 0) {
        return true;
      } else {
        return false;
      }
    }
    case 1: {
      if (_x_143.$tag === 1) {
        return true;
      } else {
        return false;
      }
    }
    case 2: {
      if (_x_143.$tag === 2) {
        return true;
      } else {
        return false;
      }
    }
    case 3: {
      if (_x_143.$tag === 3) {
        return true;
      } else {
        return false;
      }
    }
    case 4: {
      if (_x_143.$tag === 4) {
        return true;
      } else {
        return false;
      }
    }
    case 5: {
      if (_x_143.$tag === 5) {
        return true;
      } else {
        return false;
      }
    }
    case 6: {
      if (_x_143.$tag === 6) {
        return true;
      } else {
        return false;
      }
    }
    case 7: {
      if (_x_143.$tag === 7) {
        return true;
      } else {
        return false;
      }
    }
    default: {
      const _Custom = _x_142;
      const _$42$x0_144 = _Custom._0;
      if (_x_143.$tag === 8) {
        const _Custom$2 = _x_143;
        const _$42$y0_145 = _Custom$2._0;
        return _$42$x0_144 === _$42$y0_145;
      } else {
        return false;
      }
    }
  }
}
function _M0MP33wei4deng4core4Node11new_2einnerGRP33wei4deng4demo7ChatMsgE(kind, key, props, on, text, children) {
  return new _M0TP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgE(kind, key, props, on, text, children);
}
function _M0MP33wei4deng4core4Node3newGRP33wei4deng4demo7ChatMsgE(kind, key$46$opt, props$46$opt, on$46$opt, text$46$opt, children$46$opt) {
  let key;
  if (key$46$opt === undefined) {
    key = "";
  } else {
    const _Some = key$46$opt;
    key = _Some;
  }
  let props;
  if (props$46$opt.$tag === 1) {
    const _Some = props$46$opt;
    props = _Some._0;
  } else {
    props = [];
  }
  let on;
  if (on$46$opt.$tag === 1) {
    const _Some = on$46$opt;
    on = _Some._0;
  } else {
    on = [];
  }
  let text;
  if (text$46$opt === undefined) {
    text = "";
  } else {
    const _Some = text$46$opt;
    text = _Some;
  }
  let children;
  if (children$46$opt.$tag === 1) {
    const _Some = children$46$opt;
    children = _Some._0;
  } else {
    children = [];
  }
  return _M0MP33wei4deng4core4Node11new_2einnerGRP33wei4deng4demo7ChatMsgE(kind, key, props, on, text, children);
}
function _M0FP33wei4deng4core14column_2einnerGRP33wei4deng4demo7ChatMsgE(children, props) {
  return _M0MP33wei4deng4core4Node3newGRP33wei4deng4demo7ChatMsgE(_M0DTP33wei4deng4core4Kind6Column__, undefined, new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4Some(props), _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4None__, undefined, new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4Some(children));
}
function _M0FP33wei4deng4core11row_2einnerGRP33wei4deng4demo7ChatMsgE(children, props) {
  return _M0MP33wei4deng4core4Node3newGRP33wei4deng4demo7ChatMsgE(_M0DTP33wei4deng4core4Kind3Row__, undefined, new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4Some(props), _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4None__, undefined, new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4Some(children));
}
function _M0FP33wei4deng4core14scroll_2einnerGRP33wei4deng4demo7ChatMsgE(child, key) {
  return _M0MP33wei4deng4core4Node3newGRP33wei4deng4demo7ChatMsgE(_M0DTP33wei4deng4core4Kind6Scroll__, key, _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4None__, _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4None__, undefined, new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4Some([child]));
}
function _M0FP33wei4deng4core12text_2einnerGRP33wei4deng4demo7ChatMsgE(content, props) {
  return _M0MP33wei4deng4core4Node3newGRP33wei4deng4demo7ChatMsgE(_M0DTP33wei4deng4core4Kind4Text__, undefined, new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4Some(props), _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4None__, content, _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4None__);
}
function _M0FP33wei4deng4core14button_2einnerGRP33wei4deng4demo7ChatMsgE(label, click, props) {
  return _M0MP33wei4deng4core4Node3newGRP33wei4deng4demo7ChatMsgE(_M0DTP33wei4deng4core4Kind6Button__, undefined, new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4Some(props), new _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4Some([{ _0: 0, _1: new _M0DTP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgE6Simple(click) }]), label, _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4None__);
}
function _M0FP33wei4deng4core6buttonGRP33wei4deng4demo7ChatMsgE(label, click, props$46$opt) {
  let props;
  if (props$46$opt.$tag === 1) {
    const _Some = props$46$opt;
    props = _Some._0;
  } else {
    props = [];
  }
  return _M0FP33wei4deng4core14button_2einnerGRP33wei4deng4demo7ChatMsgE(label, click, props);
}
function _M0FP33wei4deng4core19text__input_2einnerGRP33wei4deng4demo7ChatMsgE(value, on_input, on_submit, key, props) {
  const handlers = [{ _0: 1, _1: new _M0DTP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgE4Text(on_input) }];
  if (on_submit === undefined) {
  } else {
    const _Some = on_submit;
    const _msg = _Some;
    _M0MPC15array5Array4pushGRPC14json10WriteFrameE(handlers, { _0: 2, _1: new _M0DTP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgE6Simple(_msg) });
  }
  return _M0MP33wei4deng4core4Node3newGRP33wei4deng4demo7ChatMsgE(_M0DTP33wei4deng4core4Kind9TextInput__, key, new _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4Some(props), new _M0DTPC16option6OptionGRPB5ArrayGURP33wei4deng4core5EventRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEEE4Some(handlers), value, _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgEEE4None__);
}
function _M0MP33wei4deng4core4Node5keyedGRP33wei4deng4demo7ChatMsgE(self, key) {
  return new _M0TP33wei4deng4core4NodeGRP33wei4deng4demo7ChatMsgE(self.kind, key, self.props, self.on, self.text, self.children);
}
function _M0MP33wei4deng4core10Reconciler3newGRP33wei4deng4demo7ChatMsgE() {
  const _bind = [];
  return new _M0TP33wei4deng4core10ReconcilerGRP33wei4deng4demo7ChatMsgE(1, _M0MPB3Map3MapGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(new _M0TPB9ArrayViewGUiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEEE(_bind, 0, 0), undefined), []);
}
function _M0MP33wei4deng4core7Runtime11new_2einnerGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(model, update, view, mount) {
  return new _M0TP33wei4deng4core7RuntimeGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(model, update, view, _M0MP33wei4deng4core10Reconciler3newGRP33wei4deng4demo7ChatMsgE(), [], mount);
}
function _M0FP33wei4deng4core12emit__removeGRP33wei4deng4demo7ChatMsgE(instance, ops) {
  _M0MPC15array5Array4pushGRPC14json10WriteFrameE(ops, new _M0DTP33wei4deng4core2Op6Remove(instance.id));
}
function _M0MP33wei4deng4core10Reconciler5allocGRP33wei4deng4demo7ChatMsgE(self) {
  const id = self.next_id;
  self.next_id = id + 1 | 0;
  return id;
}
function _M0MP33wei4deng4core10Reconciler18register__handlersGRP33wei4deng4demo7ChatMsgE(self, node) {
  const ids = [];
  const _bind = node.on;
  const _bind$2 = _bind.length;
  let _tmp = 0;
  while (true) {
    const _ = _tmp;
    if (_ < _bind$2) {
      const pair = _bind[_];
      const _event = pair._0;
      const _handler = pair._1;
      const id = _M0MP33wei4deng4core10Reconciler5allocGRP33wei4deng4demo7ChatMsgE(self);
      _M0MPB3Map3setGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self.handlers, id, _handler);
      _M0MPC15array5Array4pushGRPC14json10WriteFrameE(ids, { _0: _event, _1: id });
      _tmp = _ + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  return ids;
}
function _M0MP33wei4deng4core10Reconciler12emit__createGRP33wei4deng4demo7ChatMsgE(self, node, parent, index, ops) {
  const id = _M0MP33wei4deng4core10Reconciler5allocGRP33wei4deng4demo7ChatMsgE(self);
  const on = _M0MP33wei4deng4core10Reconciler18register__handlersGRP33wei4deng4demo7ChatMsgE(self, node);
  _M0MPC15array5Array4pushGRPC14json10WriteFrameE(ops, new _M0DTP33wei4deng4core2Op6Create(id, parent, index, node.kind, node.key, node.props, node.text, on));
  const children = [];
  const _bind = node.children;
  const _bind$2 = _bind.length;
  let _tmp = 0;
  while (true) {
    const i = _tmp;
    if (i < _bind$2) {
      const child = _bind[i];
      _M0MPC15array5Array4pushGRPC14json10WriteFrameE(children, _M0MP33wei4deng4core10Reconciler12emit__createGRP33wei4deng4demo7ChatMsgE(self, child, id, i, ops));
      _tmp = i + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  return new _M0TP33wei4deng4core8InstanceGRP33wei4deng4demo7ChatMsgE(id, node.kind, node.key, children);
}
function _M0MP33wei4deng4core10Reconciler19reconcile__childrenGRP33wei4deng4demo7ChatMsgE(self, old_children, new_children, parent, ops) {
  const result = [];
  const common = old_children.length < new_children.length ? old_children.length : new_children.length;
  let _tmp = 0;
  while (true) {
    const i = _tmp;
    if (i < common) {
      _M0MPC15array5Array4pushGRPC14json10WriteFrameE(result, _M0MP33wei4deng4core10Reconciler15reconcile__nodeGRP33wei4deng4demo7ChatMsgE(self, _M0MPC15array5Array2atGRPB4JsonE(old_children, i), _M0MPC15array5Array2atGRPB4JsonE(new_children, i), parent, i, ops));
      _tmp = i + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  let _tmp$2 = old_children.length - 1 | 0;
  while (true) {
    const i = _tmp$2;
    if (i >= common) {
      _M0FP33wei4deng4core12emit__removeGRP33wei4deng4demo7ChatMsgE(_M0MPC15array5Array2atGRPB4JsonE(old_children, i), ops);
      _tmp$2 = i - 1 | 0;
      continue;
    } else {
      break;
    }
  }
  let _tmp$3 = common;
  while (true) {
    const i = _tmp$3;
    if (i < new_children.length) {
      _M0MPC15array5Array4pushGRPC14json10WriteFrameE(result, _M0MP33wei4deng4core10Reconciler12emit__createGRP33wei4deng4demo7ChatMsgE(self, _M0MPC15array5Array2atGRPB4JsonE(new_children, i), parent, i, ops));
      _tmp$3 = i + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  return result;
}
function _M0MP33wei4deng4core10Reconciler15reconcile__nodeGRP33wei4deng4demo7ChatMsgE(self, old, node, parent, index, ops) {
  _L: {
    if (old === undefined) {
      break _L;
    } else {
      const _Some = old;
      const _inst = _Some;
      if (_M0IP33wei4deng4core4KindPB2Eq5equal(_inst.kind, node.kind) && _inst.key === node.key) {
        const on = _M0MP33wei4deng4core10Reconciler18register__handlersGRP33wei4deng4demo7ChatMsgE(self, node);
        _M0MPC15array5Array4pushGRPC14json10WriteFrameE(ops, new _M0DTP33wei4deng4core2Op6Update(_inst.id, node.props, node.text, on));
        const children = _M0MP33wei4deng4core10Reconciler19reconcile__childrenGRP33wei4deng4demo7ChatMsgE(self, _inst.children, node.children, _inst.id, ops);
        return new _M0TP33wei4deng4core8InstanceGRP33wei4deng4demo7ChatMsgE(_inst.id, _inst.kind, _inst.key, children);
      } else {
        break _L;
      }
    }
  }
  return _M0MP33wei4deng4core10Reconciler12emit__createGRP33wei4deng4demo7ChatMsgE(self, node, parent, index, ops);
}
function _M0MP33wei4deng4core10Reconciler6renderGRP33wei4deng4demo7ChatMsgE(self, nodes, mount, ops) {
  self.instances = _M0MP33wei4deng4core10Reconciler19reconcile__childrenGRP33wei4deng4demo7ChatMsgE(self, self.instances, nodes, mount, ops);
}
function _M0MP33wei4deng4core7Runtime6renderGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self) {
  const _func = self.view;
  const nodes = _func(self.model);
  _M0MP33wei4deng4core10Reconciler6renderGRP33wei4deng4demo7ChatMsgE(self.reconciler, nodes, self.mount, self.pending);
}
function _M0MP33wei4deng4core7Runtime5drainGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self) {
  const ops = self.pending;
  self.pending = [];
  return ops;
}
function _M0MP33wei4deng4core7Runtime5startGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self) {
  _M0MP33wei4deng4core7Runtime6renderGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self);
  return _M0MP33wei4deng4core7Runtime5drainGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self);
}
function _M0MP33wei4deng4core7Runtime8dispatchGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self, msg) {
  const _func = self.update;
  self.model = _func(msg, self.model);
  _M0MP33wei4deng4core7Runtime6renderGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self);
}
function _M0MP33wei4deng4core10Reconciler7handlerGRP33wei4deng4demo7ChatMsgE(self, id) {
  return _M0MPB3Map3getGiRP33wei4deng4core7HandlerGRP33wei4deng4demo7ChatMsgEE(self.handlers, id);
}
function _M0MP33wei4deng4core7Runtime15dispatch__eventGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self, handler_id, payload) {
  const _bind = _M0MP33wei4deng4core10Reconciler7handlerGRP33wei4deng4demo7ChatMsgE(self.reconciler, handler_id);
  if (_bind === undefined) {
    return false;
  } else {
    const _Some = _bind;
    const _x = _Some;
    if (_x.$tag === 0) {
      const _Simple = _x;
      const _msg = _Simple._0;
      _M0MP33wei4deng4core7Runtime8dispatchGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self, _msg);
      return true;
    } else {
      const _Text = _x;
      const _f = _Text._0;
      _M0MP33wei4deng4core7Runtime8dispatchGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(self, _f(payload));
      return true;
    }
  }
}
function _M0MP33wei4deng4demo9ChatModel3new() {
  return new _M0TP33wei4deng4demo9ChatModel([_M0MP33wei4deng4demo9ChatModel3newN6recordS19, _M0MP33wei4deng4demo9ChatModel3newN6recordS20], "", 3);
}
function _M0FP33wei4deng4demo12chat__update(msg, model) {
  switch (msg.$tag) {
    case 0: {
      const _EditDraft = msg;
      const _s = _EditDraft._0;
      return new _M0TP33wei4deng4demo9ChatModel(model.messages, _s, model.next_id);
    }
    case 1: {
      if (model.draft === "") {
        return model;
      }
      const messages = model.messages;
      _M0MPC15array5Array4pushGRPC14json10WriteFrameE(messages, new _M0TP33wei4deng4demo7Message(model.next_id, "me", model.draft, true));
      return new _M0TP33wei4deng4demo9ChatModel(messages, "", model.next_id + 1 | 0);
    }
    default: {
      const _Receive = msg;
      const _body = _Receive._0;
      const messages$2 = model.messages;
      _M0MPC15array5Array4pushGRPC14json10WriteFrameE(messages$2, new _M0TP33wei4deng4demo7Message(model.next_id, "Lin", _body, false));
      return new _M0TP33wei4deng4demo9ChatModel(model.messages, model.draft, model.next_id + 1 | 0);
    }
  }
}
function _M0FP33wei4deng4demo6bubble(m) {
  const bg = m.outgoing ? 689407 : 15329771;
  return _M0MP33wei4deng4core4Node5keyedGRP33wei4deng4demo7ChatMsgE(_M0FP33wei4deng4core14column_2einnerGRP33wei4deng4demo7ChatMsgE([_M0FP33wei4deng4core12text_2einnerGRP33wei4deng4demo7ChatMsgE(m.author, [_M0FP33wei4deng4demo6bubbleN6constrS21, _M0FP33wei4deng4demo6bubbleN6constrS22]), _M0FP33wei4deng4core12text_2einnerGRP33wei4deng4demo7ChatMsgE(m.body, [_M0FP33wei4deng4demo6bubbleN6constrS23])], [_M0FP33wei4deng4demo6bubbleN6constrS24, new _M0DTP33wei4deng4core4Prop10Background(bg), _M0FP33wei4deng4demo6bubbleN6constrS25, _M0FP33wei4deng4demo6bubbleN6constrS26]), _M0MPC13int3Int18to__string_2einner(m.id, 10));
}
function _M0FP33wei4deng4demo10chat__view(model) {
  const _p = model.messages;
  const _p$2 = new Array(_p.length);
  const _p$3 = _p.length;
  let _tmp = 0;
  while (true) {
    const _p$4 = _tmp;
    if (_p$4 < _p$3) {
      const _p$5 = _p[_p$4];
      _p$2[_p$4] = _M0FP33wei4deng4demo6bubble(_p$5);
      _tmp = _p$4 + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  const bubbles = _p$2;
  return [_M0FP33wei4deng4core14column_2einnerGRP33wei4deng4demo7ChatMsgE([_M0FP33wei4deng4core14scroll_2einnerGRP33wei4deng4demo7ChatMsgE(_M0FP33wei4deng4core14column_2einnerGRP33wei4deng4demo7ChatMsgE(bubbles, [_M0FP33wei4deng4demo10chat__viewN6constrS27]), "messages"), _M0FP33wei4deng4core11row_2einnerGRP33wei4deng4demo7ChatMsgE([_M0FP33wei4deng4core19text__input_2einnerGRP33wei4deng4demo7ChatMsgE(model.draft, (s) => new _M0DTP33wei4deng4demo7ChatMsg9EditDraft(s), _M0DTP33wei4deng4demo7ChatMsg4Send__, "composer", [_M0FP33wei4deng4demo10chat__viewN6constrS28, new _M0DTP33wei4deng4core4Prop5Width(_M0DTP33wei4deng4core4Size4Fill__)]), _M0FP33wei4deng4core6buttonGRP33wei4deng4demo7ChatMsgE("发送", _M0DTP33wei4deng4demo7ChatMsg4Send__, _M0DTPC16option6OptionGRPB5ArrayGRP33wei4deng4core4PropEE4None__)], [_M0FP33wei4deng4demo10chat__viewN6constrS29, _M0FP33wei4deng4demo10chat__viewN6constrS30])], [new _M0DTP33wei4deng4core4Prop5Width(_M0DTP33wei4deng4core4Size4Fill__), new _M0DTP33wei4deng4core4Prop6Height(_M0DTP33wei4deng4core4Size4Fill__)])];
}
function _M0FP33wei4deng3web10size__json(s) {
  switch (s.$tag) {
    case 0: {
      const _p = "auto";
      const _bind = [{ _0: "type", _1: new _M0DTPB4Json6String(_p) }];
      const _p$2 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind, 0, 1), undefined);
      return new _M0DTPB4Json6Object(_p$2);
    }
    case 1: {
      const _Px = s;
      const _n = _Px._0;
      const _p$3 = "px";
      const _bind$2 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$3) }, { _0: "value", _1: _M0IPC16double6DoublePB6ToJson8to__json(_n) }];
      const _p$4 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$2, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$4);
    }
    default: {
      const _p$5 = "fill";
      const _bind$3 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$5) }];
      const _p$6 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$3, 0, 1), undefined);
      return new _M0DTPB4Json6Object(_p$6);
    }
  }
}
function _M0FP33wei4deng3web10prop__json(p) {
  switch (p.$tag) {
    case 0: {
      const _Width = p;
      const _s = _Width._0;
      const _p = "width";
      const _bind = [{ _0: "type", _1: new _M0DTPB4Json6String(_p) }, { _0: "size", _1: _M0FP33wei4deng3web10size__json(_s) }];
      const _p$2 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$2);
    }
    case 1: {
      const _Height = p;
      const _s$2 = _Height._0;
      const _p$3 = "height";
      const _bind$2 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$3) }, { _0: "size", _1: _M0FP33wei4deng3web10size__json(_s$2) }];
      const _p$4 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$2, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$4);
    }
    case 2: {
      const _Gap = p;
      const _n = _Gap._0;
      const _p$5 = "gap";
      const _bind$3 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$5) }, { _0: "value", _1: _M0IPC16double6DoublePB6ToJson8to__json(_n) }];
      const _p$6 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$3, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$6);
    }
    case 3: {
      const _Padding = p;
      const _n$2 = _Padding._0;
      const _p$7 = "padding";
      const _bind$4 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$7) }, { _0: "value", _1: _M0IPC16double6DoublePB6ToJson8to__json(_n$2) }];
      const _p$8 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$4, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$8);
    }
    case 4: {
      const _FontSize = p;
      const _n$3 = _FontSize._0;
      const _p$9 = "font-size";
      const _bind$5 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$9) }, { _0: "value", _1: _M0IPC16double6DoublePB6ToJson8to__json(_n$3) }];
      const _p$10 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$5, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$10);
    }
    case 5: {
      const _Bold = p;
      const _b = _Bold._0;
      const _p$11 = "bold";
      const _bind$6 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$11) }, { _0: "value", _1: _M0IPC14bool4BoolPB6ToJson8to__json(_b) }];
      const _p$12 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$6, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$12);
    }
    case 6: {
      const _Color = p;
      const _c = _Color._0;
      const _p$13 = "color";
      const _bind$7 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$13) }, { _0: "value", _1: _M0IPC13int3IntPB6ToJson8to__json(_c) }];
      const _p$14 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$7, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$14);
    }
    case 7: {
      const _Background = p;
      const _c$2 = _Background._0;
      const _p$15 = "background";
      const _bind$8 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$15) }, { _0: "value", _1: _M0IPC13int3IntPB6ToJson8to__json(_c$2) }];
      const _p$16 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$8, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$16);
    }
    case 8: {
      const _Placeholder = p;
      const _s$3 = _Placeholder._0;
      const _p$17 = "placeholder";
      const _bind$9 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$17) }, { _0: "value", _1: new _M0DTPB4Json6String(_s$3) }];
      const _p$18 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$9, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$18);
    }
    case 9: {
      const _Value = p;
      const _s$4 = _Value._0;
      const _p$19 = "value";
      const _bind$10 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$19) }, { _0: "value", _1: new _M0DTPB4Json6String(_s$4) }];
      const _p$20 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$10, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$20);
    }
    default: {
      const _CornerRadius = p;
      const _n$4 = _CornerRadius._0;
      const _p$21 = "corner-radius";
      const _bind$11 = [{ _0: "type", _1: new _M0DTPB4Json6String(_p$21) }, { _0: "value", _1: _M0IPC16double6DoublePB6ToJson8to__json(_n$4) }];
      const _p$22 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$11, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$22);
    }
  }
}
function _M0FP33wei4deng3web10kind__name(k) {
  switch (k.$tag) {
    case 0: {
      return "column";
    }
    case 1: {
      return "row";
    }
    case 2: {
      return "scroll";
    }
    case 3: {
      return "text";
    }
    case 4: {
      return "button";
    }
    case 5: {
      return "text-input";
    }
    case 6: {
      return "image";
    }
    case 7: {
      return "spacer";
    }
    default: {
      const _Custom = k;
      const _name = _Custom._0;
      return `custom:${_name}`;
    }
  }
}
function _M0FP33wei4deng3web11event__name(e) {
  switch (e) {
    case 0: {
      return "click";
    }
    case 1: {
      return "input";
    }
    default: {
      return "submit";
    }
  }
}
function _M0FP33wei4deng3web8on__json(on) {
  const _p = new Array(on.length);
  const _p$2 = on.length;
  let _tmp = 0;
  while (true) {
    const _p$3 = _tmp;
    if (_p$3 < _p$2) {
      const _p$4 = on[_p$3];
      const _p$5 = _M0FP33wei4deng3web11event__name(_p$4._0);
      const _tmp$2 = new _M0DTPB4Json6String(_p$5);
      const _p$6 = _p$4._1 + 0;
      const _p$7 = undefined;
      const _p$8 = [_tmp$2, new _M0DTPB4Json6Number(_p$6, _p$7)];
      _p[_p$3] = new _M0DTPB4Json5Array(_p$8);
      _tmp = _p$3 + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  const _p$3 = _p;
  return new _M0DTPB4Json5Array(_p$3);
}
function _M0FP33wei4deng3web11props__json(props) {
  const _p = new Array(props.length);
  const _p$2 = props.length;
  let _tmp = 0;
  while (true) {
    const _p$3 = _tmp;
    if (_p$3 < _p$2) {
      const _p$4 = props[_p$3];
      _p[_p$3] = _M0FP33wei4deng3web10prop__json(_p$4);
      _tmp = _p$3 + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  const _p$3 = _p;
  return new _M0DTPB4Json5Array(_p$3);
}
function _M0FP33wei4deng3web8op__json(op) {
  switch (op.$tag) {
    case 0: {
      const _Create = op;
      const _id = _Create._0;
      const _parent = _Create._1;
      const _index = _Create._2;
      const _kind = _Create._3;
      const _key = _Create._4;
      const _props = _Create._5;
      const _text = _Create._6;
      const _on = _Create._7;
      const _p = "create";
      const _tmp = { _0: "op", _1: new _M0DTPB4Json6String(_p) };
      const _tmp$2 = { _0: "id", _1: _M0IPC13int3IntPB6ToJson8to__json(_id) };
      const _tmp$3 = { _0: "parent", _1: _M0IPC13int3IntPB6ToJson8to__json(_parent) };
      const _tmp$4 = { _0: "index", _1: _M0IPC13int3IntPB6ToJson8to__json(_index) };
      const _p$2 = _M0FP33wei4deng3web10kind__name(_kind);
      const _bind = [_tmp, _tmp$2, _tmp$3, _tmp$4, { _0: "kind", _1: new _M0DTPB4Json6String(_p$2) }, { _0: "key", _1: new _M0DTPB4Json6String(_key) }, { _0: "props", _1: _M0FP33wei4deng3web11props__json(_props) }, { _0: "text", _1: new _M0DTPB4Json6String(_text) }, { _0: "on", _1: _M0FP33wei4deng3web8on__json(_on) }];
      const _p$3 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind, 0, 9), undefined);
      return new _M0DTPB4Json6Object(_p$3);
    }
    case 1: {
      const _Update = op;
      const _id$2 = _Update._0;
      const _props$2 = _Update._1;
      const _text$2 = _Update._2;
      const _on$2 = _Update._3;
      const _p$4 = "update";
      const _bind$2 = [{ _0: "op", _1: new _M0DTPB4Json6String(_p$4) }, { _0: "id", _1: _M0IPC13int3IntPB6ToJson8to__json(_id$2) }, { _0: "props", _1: _M0FP33wei4deng3web11props__json(_props$2) }, { _0: "text", _1: new _M0DTPB4Json6String(_text$2) }, { _0: "on", _1: _M0FP33wei4deng3web8on__json(_on$2) }];
      const _p$5 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$2, 0, 5), undefined);
      return new _M0DTPB4Json6Object(_p$5);
    }
    default: {
      const _Remove = op;
      const _id$3 = _Remove._0;
      const _p$6 = "remove";
      const _bind$3 = [{ _0: "op", _1: new _M0DTPB4Json6String(_p$6) }, { _0: "id", _1: _M0IPC13int3IntPB6ToJson8to__json(_id$3) }];
      const _p$7 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind$3, 0, 2), undefined);
      return new _M0DTPB4Json6Object(_p$7);
    }
  }
}
function _M0FP33wei4deng3web9ops__json(ops) {
  const _p = new Array(ops.length);
  const _p$2 = ops.length;
  let _tmp = 0;
  while (true) {
    const _p$3 = _tmp;
    if (_p$3 < _p$2) {
      const _p$4 = ops[_p$3];
      _p[_p$3] = _M0FP33wei4deng3web8op__json(_p$4);
      _tmp = _p$3 + 1 | 0;
      continue;
    } else {
      break;
    }
  }
  const _p$3 = _p;
  const _bind = [{ _0: "ops", _1: new _M0DTPB4Json5Array(_p$3) }];
  const _p$4 = _M0MPB3Map3MapGsRPB4JsonE(new _M0TPB9ArrayViewGUsRPB4JsonEE(_bind, 0, 1), undefined);
  return _M0MPC14json4Json17stringify_2einner(new _M0DTPB4Json6Object(_p$4), false, 0, undefined);
}
function _M0FP33wei4deng3web5start() {
  return _M0FP33wei4deng3web9ops__json(_M0MP33wei4deng4core7Runtime5startGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(_M0FP33wei4deng3web13chat__runtime));
}
function _M0FP33wei4deng3web15dispatch__event(handler_id, payload) {
  _M0MP33wei4deng4core7Runtime15dispatch__eventGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(_M0FP33wei4deng3web13chat__runtime, handler_id, payload);
  return _M0FP33wei4deng3web9ops__json(_M0MP33wei4deng4core7Runtime5drainGRP33wei4deng4demo9ChatModelRP33wei4deng4demo7ChatMsgE(_M0FP33wei4deng3web13chat__runtime));
}
export { _M0FP33wei4deng3web5start as start, _M0FP33wei4deng3web15dispatch__event as dispatch_event }
