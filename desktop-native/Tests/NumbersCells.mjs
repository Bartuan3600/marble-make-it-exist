// Execute the actual JavaScript sent to osascript, with a fictional Numbers object.
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import vm from 'node:vm'
import test from 'node:test'

const swift = readFileSync(new URL('../Sources/PipCore/NumbersDocument.swift', import.meta.url), 'utf8')
const script = new vm.Script(swift.split('static let script = #"""')[1].split('"""#')[0] + '\nrun()')
const cell = (value, format = 'text', display = String(value), formula = null) => ({
  format: () => format, value: () => value, formattedValue: () => display, formula: () => formula
})

function sheet(amount, blank = cell(null, 'automatic')) {
  const request = {path:'/tmp/test.numbers', sheet:'June', table:'Log'}
  const cells = [[cell('Reference'),cell('Price')],[cell('X1'),amount],[cell(null),blank]]
  const rows = cells.map(row => ({cells:row}))
  const table = {rows, name:()=>request.table, locked:()=>false, headerRowCount:()=>1,
    footerRowCount:()=>0, rowCount:()=>3, columnCount:()=>2}
  const doc = {file:()=>request.path, activeSheet:()=>({name:()=>request.sheet,tables:{byName:()=>table}})}
  const app = {running:()=>true,frontmost:()=>true,documents:[doc]}
  const writes = []
  cells[2] = cells[2].map((c,index) => new Proxy(c, {set(target,name,value) {
    assert.equal(name,'value')
    writes.push([index,value])
    target.value = () => value
    target.formattedValue = () => String(value)
    return true
  }}))
  rows[2].cells = cells[2]
  const read = (update = {}) => JSON.parse(script.runInNewContext({
    ObjC:{import(){}, unwrap:x=>x}, Application:()=>app,
    $:{NSFileHandle:{fileHandleWithStandardInput:{}},NSString:{alloc:{
      initWithDataEncoding:()=>JSON.stringify({...request,...update})}}}
  },{timeout:1000}))
  return {read,writes,app,cells}
}

test('numbers keep both the stored amount and its local display, including zero',()=>{
  for (const [value,format,display] of [[43.2,'currency','43,20\u00a0€'],[0,'number','0.00'],
    [7351,'automatic','7,351'],[24.091,'currency','$24.09']]) {
    const {read,writes}=sheet(cell(value,format,display))
    const snapshot=read()
    assert.equal(snapshot.rows[0][1],display)
    assert.equal(snapshot.numbers[0][1],value)
    assert.deepEqual(writes,[])
  }
})

test('a change under the same rounded display stops the entire request',()=>{
  const {read,writes,cells}=sheet(cell(24.09,'currency','$24.09'))
  const expected=read()
  cells[1][1]=cell(24.091,'currency','$24.09')
  assert.throws(()=>read({expected,row:3,values:['X2','$39.10']}))
  assert.deepEqual(writes,[])
})

test('text IDs, empty rows and foreground checks survive write and Undo',()=>{
  for (const format of ['text','automatic',undefined]) {
    const {read,writes,app}=sheet(cell('007',format),cell(null,format))
    const before=read()
    assert.deepEqual(before.rows,[['X1','007'],['','']])
    const after=read({expected:before,row:3,values:['X2','008']})
    assert.deepEqual(after.rows,[['X1','007'],['X2','008']])
    assert.deepEqual(read({expected:after,row:3,values:['','']}),before)
    app.frontmost=()=>false
    assert.throws(()=>read({expected:before,row:3,values:['X2','008']}))
    assert.equal(writes.length,4)
  }
})

test('preflight all columns and preserve units in numeric destinations',()=>{
  for (const [format,unit] of [['number',null],['currency','£']]) {
    const {read,writes}=sheet(cell('label'),cell(null,format))
    const expected=read()
    const put=(value,amount)=>read({expected,row:3,values:['X2',value],amounts:[null,amount]})
    assert.throws(()=>put('free text',null))
    assert.throws(()=>unit ? put('40',{value:40}) : put('€40',{unit:'€',value:40}))
    assert.deepEqual(writes,[])
    put(unit ? '£40.75' : '40.75',{unit,value:40.75})
    assert.deepEqual(writes,[[0,'X2'],[1,unit ? '£40.75' : 40.75]])
  }
})

test('formulas, unsupported types and uninspectable values fail closed',()=>{
  for (const c of [cell(1,'currency','$1','=1'),cell('a','text','a','=a'),
    cell(1,'date and time'),cell(true,'automatic'),cell(1,'percent'),cell(1,'checkbox'),
    cell(NaN,'number'),cell(Infinity,'currency'),cell(55,'currency','')]) {
    assert.throws(()=>sheet(c).read())
  }
})
