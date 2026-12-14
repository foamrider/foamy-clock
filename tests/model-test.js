const assert = require('node:assert/strict')
const M = require('../Model.js')
assert.equal(M.normalizedWeekStart('locale',0),0)
assert.equal(M.normalizedWeekStart('monday',0),1)
assert.equal(M.clockNeedsSeconds("HH:mm 'seconds'"),false)
assert.equal(M.clockNeedsSeconds('HH:mm:ss'),true)
const ring=M.clockFormatRing('custom','alternate',M.clockFormats(false))
let current=ring[0];const seen=new Set()
for (let i=0;i<ring.length;i++) { seen.add(current);current=M.nextClockFormat(ring,current) }
assert.equal(seen.size,ring.length)
assert.equal(current,ring[0])
// The week-start toggle flips Monday and Sunday; any other start lands on Monday.
assert.deepEqual([1,0,6].map(M.toggledWeekStart),[0,1,1])
console.log('ok — week starts, format cycling')
