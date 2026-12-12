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
  const tables = new Map([[request.table,table]])
  const doc = {file:()=>request.path, activeSheet:()=>({name:()=>request.sheet,tables:{byName:name=>tables.get(name)}})}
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
  return {read,writes,app,cells,table,tables}
}

test('one row request checks the selected source and destination before any write',()=>{
  for (const change of ['none','wrong sheet','different source value','formula','changed target']) {
    const {read,writes,table,tables,cells}=sheet(cell(29,'currency','29,00 €'))
    const expected=read()
    const source={...expected,table:'Inbox'}
    const rows=cells.map(row=>({cells:row.slice()}))
    tables.set('Inbox',{...table,name:()=>'Inbox',rows})
    if(change==='wrong sheet') source.sheet='Another sheet'
    if(change==='different source value') rows[1].cells[1]=cell(29.001,'currency','29,00 €')
    if(change==='formula') rows[1].cells[0]=cell('X1','text','X1','=A1')
    if(change==='changed target') cells[2][1]=cell('user edit')
    const write=()=>read({expected,source,row:3,values:['X2','€1,840.00']})
    if(change==='none') assert.equal(write().rows[1][1],'€1,840.00')
    else { assert.throws(write,change); assert.deepEqual(writes,[]) }
  }
})

test('column reads preserve the same cell checks and handle missing collection support',()=>{
  const {read,cells,table}=sheet(cell(1840,'currency','1.840,00 €'))
  const expected=read()
  let calls=0
  table.columns=[0,1].map(i=>({cells:Object.fromEntries(
    ['value','formula','format','formattedValue'].map(key=>[key,()=>{
      ++calls
      return cells.map(row=>row[i][key]())
    }])
  )}))
  assert.deepEqual(read(),expected)
  assert.ok(calls>0 && calls<=8)
  cells[1][1]=cell(1840,'currency','1.840,00 €','=A1')
  assert.throws(()=>read())
  cells[1][1]=cell(1840,'currency','1.840,00 €')
  table.columns[1].cells.formula=()=>[]
  assert.deepEqual(read(),expected)
  table.columns[1].cells.value=()=>{ throw Error('single cell reads only') }
  assert.deepEqual(read(),expected)
  cells[1][1]=cell(1840,'percent','1840%')
  assert.throws(()=>read())
})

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
    // Looking for work needs Numbers in front. An approved row may finish in the background,
    // but only in the same file that is still Numbers' front document.
    assert.throws(()=>read())
    read({expected:before,row:3,values:['X2','008']})
    assert.equal(writes.length,6)
    app.documents[0]={...app.documents[0],file:()=>({toString:()=>'/other.numbers'})}
    assert.throws(()=>read({expected:after,row:3,values:['','']}))
    assert.equal(writes.length,6)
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
