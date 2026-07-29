// Cross-round change decorations for the Review Center (#29).
// Swift pushes diff ranges via setReviewChanges; renderMarkdown calls
// __changesRepaint() after every re-render so marks survive DOM replacement.
(function () {
  'use strict';

  var changes = null;      // {ranges: [{start,end,kind}], removedAfter: [Int]}
  var changedBlocks = [];  // ordered marked blocks — drives scrollToChange

  function post(msg) {
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.review) {
      window.webkit.messageHandlers.review.postMessage(msg);
    }
  }

  function clear() {
    document.querySelectorAll('.mdblock.changed-added, .mdblock.changed-modified')
      .forEach(function (el) {
        el.classList.remove('changed-added', 'changed-modified', 'change-pulse', 'change-current');
      });
    document.querySelectorAll('.removed-marker').forEach(function (el) { el.remove(); });
    changedBlocks = [];
  }

  function repaint() {
    clear();
    if (!changes) { post({ type: 'changeCount', count: 0 }); return; }
    var blocks = Array.prototype.slice.call(document.querySelectorAll('.mdblock'));
    blocks.forEach(function (el) {
      var s = parseInt(el.dataset.sline, 10);
      var e = parseInt(el.dataset.eline, 10);
      var kind = null;
      (changes.ranges || []).forEach(function (r) {
        if (r.start <= e && r.end >= s) {
          kind = (kind === 'modified' || r.kind === 'modified') ? 'modified' : 'added';
        }
      });
      if (kind) { el.classList.add('changed-' + kind); changedBlocks.push(el); }
    });
    // Thin "content removed" markers — informative only, not navigable.
    (changes.removedAfter || []).forEach(function (after) {
      var anchor = null;
      blocks.forEach(function (el) {
        if (parseInt(el.dataset.eline, 10) <= after) anchor = el;
      });
      var marker = document.createElement('div');
      marker.className = 'removed-marker';
      marker.title = 'Content removed since the previous round';
      if (anchor) anchor.insertAdjacentElement('afterend', marker);
      else if (blocks.length) blocks[0].insertAdjacentElement('beforebegin', marker);
    });
    post({ type: 'changeCount', count: changedBlocks.length });
  }
  window.__changesRepaint = repaint;

  window.setReviewChanges = function (payload) {
    changes = payload || null;
    repaint();
  };

  window.scrollToChange = function (index) {
    var el = changedBlocks[index];
    if (!el) return;
    document.querySelectorAll('.change-current').forEach(function (b) {
      b.classList.remove('change-current', 'change-pulse');
    });
    el.scrollIntoView({ behavior: 'smooth', block: 'center' });
    el.classList.remove('change-pulse');
    void el.offsetWidth; // restart the animation
    el.classList.add('change-pulse', 'change-current');
  };
})();
