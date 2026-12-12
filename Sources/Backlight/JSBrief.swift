import Foundation

/// What a page logged or sent, as text, without first making all of it text.
///
/// The watchers cut a line to a couple of thousand characters, but made the whole value into JSON before cutting:
/// one `console.log` of a 30 MB buffer took the page's process from 70 MB to 1.4 GB (a number and its index for every
/// byte), and it did not answer for 100 seconds (measured 2026-12-12). This reads only as much as it will show.
nonisolated enum JSBrief {
    /// Defines `brief(value, limit, hide)`: `hide` matches the names of members whose values are not to be written.
    static let source = #"""
    const brief = (value, limit, hide) => {
      let left = limit || 2000;
      const out = [], above = [];
      const put = (s) => { if (left <= 0) return; if (s.length > left) s = s.slice(0, left); left -= s.length; out.push(s); };
      const quote = (s) => JSON.stringify(s.length > left ? s.slice(0, left) : s);
      const walk = (v, depth) => {
        if (left <= 0) return;
        if (typeof v === "string") return put(quote(v));
        if (v === null || typeof v !== "object") return put(typeof v === "bigint" ? v + "n" : typeof v === "function" ? "[function " + v.name + "]" : String(v));
        if (v instanceof Error) return put((v.name || "Error") + ": " + String(v.message).slice(0, left));
        if (typeof ArrayBuffer !== "undefined") {
          if (v instanceof ArrayBuffer) return put("ArrayBuffer(" + v.byteLength + ")");
          if (ArrayBuffer.isView(v)) {
            const n = v.length === undefined ? v.byteLength : v.length;
            put(((v.constructor && v.constructor.name) || "View") + "(" + n + ")");
            if (v.length !== undefined) put(" [" + Array.prototype.join.call(v.subarray(0, 20), ",") + (n > 20 ? ",…]" : "]"));
            return;
          }
        }
        if (typeof v.nodeType === "number" && typeof v.nodeName === "string") return put("<" + v.nodeName.toLowerCase() + ">");
        if (v instanceof Date) return put(quote(isNaN(v) ? "Invalid Date" : v.toISOString()));
        if (v instanceof Map || v instanceof Set) return put((v instanceof Map ? "Map(" : "Set(") + v.size + ")");
        if (above.indexOf(v) >= 0) return put("\"[circular]\"");
        if (depth > 8) return put("\"…\"");
        above.push(v);
        if (Array.isArray(v)) {
          put("[");
          for (let i = 0; i < v.length && left > 0; i++) { if (i) put(","); walk(v[i], depth + 1); }
          put("]");
        } else {
          put("{");
          let first = true;
          for (const k in v) {
            if (left <= 0) break;
            if (!Object.prototype.hasOwnProperty.call(v, k)) continue;
            let member; try { member = v[k]; } catch (e) { member = "[unreadable]"; }
            if (member === undefined || typeof member === "function") continue;
            put((first ? "" : ",") + quote(k) + ":"); first = false;
            if (hide && hide.test(k)) put("\"[hidden]\""); else walk(member, depth + 1);
          }
          put("}");
        }
        above.pop();
      };
      try {
        if (typeof value === "string") return value.slice(0, left);
        walk(value, 0);
      } catch (e) { put("[unreadable]"); }
      return out.join("");
    };
    """#
}
