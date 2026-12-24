//! Syncing without holding a vault while the network is slow.
//!
//! An app can't use a [`Session`] in two places at once, and a request can
//! take a minute. So [`Session::sync_step`] syncs until it needs an answer it
//! hasn't got, gives the request to the caller and undoes what it had begun.
//! With the answer it starts over and gets one request further. That's safe
//! because syncing may be stopped at any point, and because every answer is
//! checked again each time, against whatever the vault holds by then.

use super::sync::{Reply, Synced, Wire};
use super::*;

/// Every step checks all answers so far, so past this much it's better to let
/// one [`Session::sync`] have the vault to itself.
const MOST_BYTES: usize = 2 * 1024 * 1024;
/// Far more requests than any sync that isn't being strung along.
const MOST_SENT: usize = 2000;

/// A request to send, by any means and on any thread.
#[derive(Clone, PartialEq)]
pub struct Request {
    /// `GET` or `POST`.
    pub method: String,
    /// Starts with `/v1`.
    pub path: String,
    /// Who's asking.
    pub token: Option<[u8; 32]>,
    /// What to send.
    pub body: Option<Value>,
}

impl core::fmt::Debug for Request {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("Request")
    }
}

impl Request {
    /// Whether an answer to this one also answers `other`.
    fn answers(&self, other: &Self) -> bool {
        // Signing in is signed afresh each time. The answer is the same thing.
        (self.path == "/v1/session" && other.path == self.path) || self == other
    }
}

/// What [`Session::sync_step`] wants next.
#[derive(Debug)]
pub enum Step {
    /// Send this, then call [`Relay::answer`] and step again.
    Send(Request),
    /// All done.
    Done(Synced),
    /// There's a lot to fetch. Use [`Session::sync`] instead.
    Large,
}

/// One sync, taken in steps. Use it with one session, and drop it after an
/// error or anything else that talks to the server.
#[derive(Debug, Default)]
pub struct Relay {
    answers: Vec<(Request, Reply)>,
    at: usize,
    wanted: Option<Request>,
    sent: usize,
    /// Whether the last step kept something that the server took.
    stale: bool,
    done: Synced,
}

impl Relay {
    /// The server's answer to the request just given.
    pub fn answer(&mut self, request: Request, reply: Reply) {
        self.answers.push((request, reply));
    }
}

impl Wire for Relay {
    fn send(
        &mut self,
        method: &str,
        path: &str,
        token: Option<&[u8; 32]>,
        body: Option<&Value>,
    ) -> Result<Reply> {
        let request = Request {
            method: method.to_owned(),
            path: path.to_owned(),
            token: token.copied(),
            body: body.cloned(),
        };
        if let Some((r, reply)) = self.answers.get(self.at)
            && r.answers(&request)
        {
            self.at = self.at.saturating_add(1);
            return Ok(reply.clone());
        }
        // Something changed since, so the answers from here on fit no more.
        self.answers.truncate(self.at);
        self.wanted = Some(request);
        Err(Error::Offline("not asked yet".into()))
    }
}

impl Session {
    /// Go as far as the answers in `relay` allow. This takes milliseconds and
    /// never waits. Between steps the session can be used and changed freely.
    ///
    /// # Errors
    /// As [`Session::sync`].
    pub fn sync_step(&mut self, relay: &mut Relay, confirmed: bool) -> Result<Step> {
        let mut result = self.step(relay, confirmed);
        if relay.stale && relay.wanted.is_some() {
            // The vault now holds what the server took, but the answers are
            // from before that. Together they'd look like a server that has
            // forgotten something, so ask it everything again.
            relay.answers.clear();
            result = self.step(relay, confirmed);
        }
        let Some(request) = relay.wanted.take() else {
            return result.map(|()| Step::Done(relay.done));
        };
        relay.sent = relay.sent.saturating_add(1);
        if relay.sent > MOST_SENT {
            return Err(Error::Refused("busy".into()));
        }
        let bytes = relay
            .answers
            .iter()
            .map(|(_, r)| r.body.len())
            .sum::<usize>();
        if bytes > MOST_BYTES {
            return Ok(Step::Large);
        }
        Ok(Step::Send(request))
    }

    fn step(&mut self, relay: &mut Relay, confirmed: bool) -> Result<()> {
        relay.at = 0;
        relay.wanted = None;
        let mut done = Synced::default();
        let result = self.sync_with(relay, confirmed, &mut done);
        // What was fetched or sent is kept, even if the step ended early.
        relay.done.sent = relay.done.sent.saturating_add(done.sent);
        relay.done.fetched = relay.done.fetched.saturating_add(done.fetched);
        relay.stale = done.sent > 0;
        result
    }
}
