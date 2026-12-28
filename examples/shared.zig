//! A parsed certificate the parser and a connection both hold: counted shared ownership of
//! one allocation, cleaned by whichever release is last, on whichever task makes it.
const std = @import("std");
const aegis = @import("aegis");

const Certificate = struct { serial: u64, cleaned: *bool };

fn forget(certificate: *Certificate) void {
    certificate.cleaned.* = true;
}

const Held = aegis.Shared(Certificate, forget);
/// The same, for a value a cache names too: the cache's handle is weak and keeps nothing alive.
const Cached = aegis.SharedWeak(Certificate, forget);

pub fn main(init: std.process.Init) !void {
    var cleaned = false;
    var parsed = try Held.create(init.gpa, .{ .serial = 7, .cleaned = &cleaned });
    // A second handle by `retain`, never by copying one; it may go to another task.
    var connection = parsed.retain();
    parsed.release();
    aegis.assert.invariant(!cleaned and connection.get().serial == 7, "one handle still holds it");
    connection.release(); // the last release runs the cleanup and frees the block
    aegis.assert.invariant(cleaned, "cleaned once, by the last release");

    // `releaseInto` hands the value over instead: the last holder has it, with no cleanup and the block freed.
    cleaned = false;
    var renewed = try Held.create(init.gpa, .{ .serial = 8, .cleaned = &cleaned });
    var last: Certificate = undefined;
    aegis.assert.invariant(renewed.releaseInto(&last) and last.serial == 8 and !cleaned, "the certificate is the caller's now");

    cleaned = false;
    var used = try Cached.create(init.gpa, .{ .serial = 9, .cleaned = &cleaned });
    var cached = used.downgrade();
    defer cached.release();
    var found = cached.upgrade().?; // a handle like any other, while one is held
    used.release();
    aegis.assert.invariant(found.get().serial == 9 and !cleaned, "the one the cache gave holds it");
    found.release();
    aegis.assert.invariant(cleaned and cached.upgrade() == null, "gone, and the cache says so");
}
