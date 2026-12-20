import 'dart:io';
import 'dart:ui' as ui;
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/notes_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';
import 'tools_r48a_test.dart' show FakeProfileServer;

final rows = <dynamic>[{'name': '__user_notes__', 'items': [
 encodeNoteItem('Questions for my next visit','Ask about sleep quality, recent heart rate trends, and what to bring to the appointment.',DateTime(2026,12,20,9,15).millisecondsSinceEpoch),
 encodeNoteItem('Things I want to remember','Bring a water bottle, take a short break, and make time to stretch.',DateTime(2026,12,18,17,40).millisecondsSinceEpoch),
 encodeNoteItem('Weekly reflection','It helped to write things down this week. Keep tracking what feels different.',DateTime(2026,12,15,19,10).millisecondsSinceEpoch),
]}];

void main() {
 testWidgets('capture existing Notes and proposed redesign', (tester) async {
   final out=Platform.environment['NOTES_CAPTURE_OUT'];
   if(out==null) return;
   final dir=Directory(out)..createSync(recursive:true);
   TabsBackend.debugResetSharedCaches();
   NotelColors.setBrightness(Brightness.dark);
   tester.view.physicalSize=const Size(824,1780);
   tester.view.devicePixelRatio=2;
   addTearDown(tester.view.reset);
   await tester.runAsync(() async {
     await (FontLoader('Roboto')..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'))).load();
     final icons=Platform.environment['MATERIAL_ICONS_OTF'];
     if(icons!=null) {
       final b=await File(icons).readAsBytes();
       await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(b.buffer)))).load();
     }
   });
   final key=GlobalKey();
   Widget frame(Widget screen)=>RepaintBoundary(key:key,child:MaterialApp(debugShowCheckedModeBanner:false,
     theme:notelDarkTheme().copyWith(textTheme:notelDarkTheme().textTheme.apply(fontFamily:'Roboto')),home:screen));
   Future<void> shot(String name) async {
     await tester.pumpAndSettle();
     final boundary=key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
     await tester.runAsync(() async {
       final img=await boundary.toImage(pixelRatio:2);
       final data=await img.toByteData(format:ui.ImageByteFormat.png);
       img.dispose();
       await File('${dir.path}/$name.png').writeAsBytes(data!.buffer.asUint8List(data.offsetInBytes,data.lengthInBytes));
     });
   }
   final server=FakeProfileServer()..userLists=jsonEncode(rows);
   await tester.pumpWidget(frame(NotesScreen(backend:server.backend())));
   await shot('01-current-notes');
   await tester.tap(find.text('Questions for my next visit'));
   await shot('02-current-editor');
   await tester.pumpWidget(const SizedBox.shrink());
   await tester.pumpAndSettle();
   await tester.pumpWidget(frame(const NotesConcept()));
   await shot('03-redesigned-notes');
   await tester.tap(find.text('Questions for my next visit'));
   await shot('04-redesigned-editor');
   expect(tester.takeException(),isNull);
 });
}

class NotesConcept extends StatefulWidget {
 const NotesConcept({super.key});
 @override State<NotesConcept> createState()=>_NotesConceptState();
}
class _NotesConceptState extends State<NotesConcept> {
 String query='';
 final notes=parseUserNotesFromRaw(rows);
 @override Widget build(BuildContext context) {
 final filtered=notes.where((n)=>'${n.title} ${n.text}'.toLowerCase().contains(query.toLowerCase())).toList();
 return Scaffold(backgroundColor:NotelColors.palette.background,
 appBar:AppBar(backgroundColor:NotelColors.palette.background,elevation:0,
 leading:IconButton(onPressed:(){},icon:const Icon(Icons.arrow_back)),
 title:const Text('Notes',style:TextStyle(fontSize:22,fontWeight:FontWeight.bold))),
 floatingActionButton:FloatingActionButton.extended(onPressed:()=>open(null),backgroundColor:NotelColors.primary,
 foregroundColor:const Color(0xFF101014),icon:const Icon(Icons.add),label:const Text('New note',style:TextStyle(fontWeight:FontWeight.bold,fontSize:16))),
 body:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
 Padding(padding:const EdgeInsets.fromLTRB(16,12,16,18),child:TextField(onChanged:(value)=>setState(()=>query=value),
 decoration:InputDecoration(prefixIcon:const Icon(Icons.search),hintText:'Search notes',filled:true,fillColor:NotelColors.surface,
 border:OutlineInputBorder(borderRadius:BorderRadius.circular(22),borderSide:BorderSide(color:NotelColors.legacyDarkHairlineFaint)),
 enabledBorder:OutlineInputBorder(borderRadius:BorderRadius.circular(22),borderSide:BorderSide(color:NotelColors.legacyDarkHairlineFaint))))),
 Padding(padding:const EdgeInsets.symmetric(horizontal:18),child:Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[
 Text('${filtered.length} NOTES',style:TextStyle(color:NotelColors.textSecondary,fontWeight:FontWeight.w700,fontSize:12,letterSpacing:1.4)),
 Row(children:[Text('Newest',style:TextStyle(color:NotelColors.textSecondary,fontSize:13)),const SizedBox(width:6),Icon(Icons.keyboard_arrow_down,size:18,color:NotelColors.textSecondary)])])),
 const SizedBox(height:12),
 Expanded(child:ListView.separated(padding:const EdgeInsets.fromLTRB(16,0,16,95),itemCount:filtered.length,separatorBuilder:(_,__)=>const SizedBox(height:12),
 itemBuilder:(context,i){final n=filtered[i];return InkWell(onTap:()=>open(n),borderRadius:BorderRadius.circular(18),
 child:Container(padding:const EdgeInsets.fromLTRB(16,16,8,16),decoration:BoxDecoration(color:NotelColors.surface,
 borderRadius:BorderRadius.circular(18),border:Border.all(color:NotelColors.legacyDarkHairlineFaint)),
 child:Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
 Container(width:36,height:36,decoration:BoxDecoration(color:NotelColors.primary.withValues(alpha:.14),borderRadius:BorderRadius.circular(12)),child:const Icon(Icons.description_outlined,color:NotelColors.primary,size:20)),
 const SizedBox(width:12),
 Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
 Text(n.title,style:TextStyle(color:NotelColors.textPrimary,fontSize:16,fontWeight:FontWeight.w700),maxLines:2,overflow:TextOverflow.ellipsis),
 const SizedBox(height:6),Text(n.text,style:TextStyle(color:NotelColors.textSecondary,fontSize:14,height:1.42),maxLines:2,overflow:TextOverflow.ellipsis),
 const SizedBox(height:12),Text(formatNoteDate(n.timestampMs!),style:TextStyle(color:NotelColors.textSecondary,fontSize:11))])),
 IconButton(onPressed:(){},icon:Icon(Icons.more_vert,color:NotelColors.textSecondary,size:20),tooltip:'Note options'),
 ])));})),
 ]));
 }
 void open(NoteEntry? entry){Navigator.of(context).push(MaterialPageRoute(builder:(_)=>NoteEditorConcept(entry:entry)));}
}

class NoteEditorConcept extends StatefulWidget {
 final NoteEntry? entry;
 const NoteEditorConcept({super.key,this.entry});
 @override State<NoteEditorConcept> createState()=>_NoteEditorConceptState();
}
class _NoteEditorConceptState extends State<NoteEditorConcept>{
 late final title=TextEditingController(text:widget.entry?.title??'');
 late final body=TextEditingController(text:widget.entry?.text??'');
 @override void dispose(){title.dispose();body.dispose();super.dispose();}
 @override Widget build(BuildContext context)=>Scaffold(backgroundColor:NotelColors.palette.background,
 appBar:AppBar(backgroundColor:NotelColors.palette.background,elevation:0,
 title:Text(widget.entry==null?'New note':'Edit note',style:const TextStyle(fontWeight:FontWeight.bold,fontSize:20)),
 actions:[Padding(padding:const EdgeInsets.only(right:16),child:FilledButton(onPressed:()=>Navigator.pop(context),child:const Text('Save',style:TextStyle(fontWeight:FontWeight.bold))))]),
 body:SafeArea(child:Padding(padding:const EdgeInsets.fromLTRB(20,22,20,20),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
 if(widget.entry?.timestampMs!=null) Text('Created ${formatNoteDate(widget.entry!.timestampMs!)}',style:TextStyle(color:NotelColors.textSecondary,fontSize:12)),
 const SizedBox(height:14),
 TextField(controller:title,maxLines:2,minLines:1,style:TextStyle(color:NotelColors.textPrimary,fontSize:27,fontWeight:FontWeight.bold,height:1.24),
 decoration:const InputDecoration(hintText:'Title (optional)',border:InputBorder.none,contentPadding:EdgeInsets.zero)),
 const SizedBox(height:12),Divider(color:NotelColors.legacyDarkHairlineFaint),
 const SizedBox(height:12),
 Expanded(child:TextField(controller:body,expands:true,minLines:null,maxLines:null,textAlignVertical:TextAlignVertical.top,
 style:TextStyle(color:NotelColors.textPrimary,fontSize:17,height:1.6),decoration:const InputDecoration(hintText:'Write a note…',border:InputBorder.none,contentPadding:EdgeInsets.zero))),
 Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[Text('Personal note',style:TextStyle(color:NotelColors.textSecondary,fontSize:12)),Icon(Icons.more_horiz,color:NotelColors.textSecondary)])
 ]))));
}
