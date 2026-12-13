// In-memory reader. Compatible with the C# compiler bundled with Windows PowerShell 5.1.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
namespace UnitySerialized {
 public sealed class Node {
  public string Kind, Spelling; public object Value;
  public Dictionary<string,Node> Map; public List<Node> Items;
 }
 public sealed class Record {
  public string FileID, ClassID, Class, Name, Owner, Parent; public bool Stripped;
  public Node Root; public Dictionary<string,Node> Fields = new Dictionary<string,Node>(StringComparer.Ordinal);
 }
 public sealed class Document {
  public List<Record> Objects = new List<Record>(); public bool Complete=true;
  public List<string> Warnings = new List<string>(); public int Nodes;
  public Dictionary<string,Record> ByID = new Dictionary<string,Record>(StringComparer.Ordinal);
  public Dictionary<string,Record> TransformByOwner = new Dictionary<string,Record>(StringComparer.Ordinal);
 }
 public sealed class Reader {
  string[] lines; int pos, nodes, maxNodes, maxDepth; Document doc;
  static readonly Regex Header=new Regex(@"^--- !u!(\d+) &(-?\d+)( stripped)?\s*$");
  Node New(string kind,int depth) { if(depth>maxDepth || ++nodes>maxNodes) throw new Exception("Parsing budget exhausted"); return new Node{Kind=kind}; }
  Exception Bad(string reason) { return new Exception(reason+" at line "+(pos+1)); }
  int Indent(string s) { int n=0; while(n<s.Length && s[n]==' ')n++; if(n<s.Length && s[n]=='\t')throw Bad("Tab indentation unsupported"); return n; }
  void Skip() { while(pos<lines.Length && (lines[pos].Trim().Length==0 || lines[pos].TrimStart().StartsWith("#")))pos++; }
  static int Colon(string s) { char quote='\0'; int nesting=0; for(int i=0;i<s.Length;i++){char c=s[i]; if(quote!='\0'){if(c=='\\'&&quote=='"'){i++;continue;} if(c==quote){if(quote=='\''&&i+1<s.Length&&s[i+1]=='\''){i++;continue;}quote='\0';}continue;} if(c=='\''||c=='"'){quote=c;continue;} if(c=='{'||c=='[')nesting++; if(c=='}'||c==']')nesting--; if(c==':'&&nesting==0&&(i+1==s.Length||Char.IsWhiteSpace(s[i+1])))return i;}return -1; }
  static List<string> Split(string s) { var parts=new List<string>(); int start=0,n=0; char q='\0'; for(int i=0;i<s.Length;i++){char c=s[i]; if(q!='\0'){if(c=='\\'&&q=='"'){i++;continue;}if(c==q){if(q=='\''&&i+1<s.Length&&s[i+1]=='\''){i++;continue;}q='\0';}continue;}if(c=='\''||c=='"')q=c;else if(c=='{'||c=='[')n++;else if(c=='}'||c==']')n--;else if(c==','&&n==0){parts.Add(s.Substring(start,i-start).Trim());start=i+1;}}if(q!='\0'||n!=0)throw new Exception("Malformed inline collection");if(s.Substring(start).Trim().Length>0)parts.Add(s.Substring(start).Trim());return parts; }
  string Unquote(string s) {
   if(s[0]=='\''){if(s.Length<2||s[s.Length-1]!='\'')throw Bad("Unclosed scalar");return s.Substring(1,s.Length-2).Replace("''","'");}
   if(s.Length<2||s[s.Length-1]!='"')throw Bad("Unclosed scalar");
   var b=new StringBuilder();for(int i=1;i<s.Length-1;i++){char c=s[i];if(c!='\\'){b.Append(c);continue;}if(++i>=s.Length-1)throw Bad("Malformed escape");c=s[i]; string codes="0abtnvfre_ \"/\\"; string values="\0\a\b\t\n\v\f\r\u001b\u00a0 \"/\\";int k=codes.IndexOf(c);if(k>=0)b.Append(values[k]);else if(c=='u'||c=='U'||c=='x'){int len=c=='U'?8:c=='u'?4:2;if(i+len>=s.Length)throw Bad("Malformed Unicode escape");int code=Int32.Parse(s.Substring(i+1,len),NumberStyles.HexNumber);b.Append(Char.ConvertFromUtf32(code));i+=len;}else throw Bad("Unsupported escape");}return b.ToString();
  }
  static string StripComment(string s) {char q='\0';for(int i=0;i<s.Length;i++){char c=s[i];if(q!='\0'){if(c=='\\'&&q=='"'){i++;continue;}if(c==q){if(q=='\''&&i+1<s.Length&&s[i+1]=='\''){i++;continue;}q='\0';}continue;}if(c=='\''||c=='"')q=c;else if(c=='#'&&(i==0||Char.IsWhiteSpace(s[i-1])))return s.Substring(0,i).TrimEnd();}return s;}
  Node Inline(string text,int depth,string field=null) {
   text=StripComment(text.Trim());Node n;
   if(text.StartsWith("{")||text.StartsWith("[")){bool map=text[0]=='{'; if(text.Length<2||text[text.Length-1]!=(map?'}':']'))throw Bad("Malformed inline collection");n=New(map?"mapping":"sequence",depth);if(map)n.Map=new Dictionary<string,Node>(StringComparer.Ordinal);else n.Items=new List<Node>(); foreach(string p in Split(text.Substring(1,text.Length-2))){if(map){int c=Colon(p);if(c<0)throw Bad("Malformed inline mapping");string key=Key(p.Substring(0,c));if(n.Map.ContainsKey(key))throw Bad("Duplicate key");n.Map.Add(key,Inline(p.Substring(c+1),depth+1,key));}else n.Items.Add(Inline(p,depth+1));}return n;}
   n=New("scalar",depth);n.Spelling=text;
   if(text.StartsWith("'")||text.StartsWith("\"")){n.Value=Unquote(text);return n;}
   if(text.StartsWith("!")||text.StartsWith("&")||text.StartsWith("*"))throw Bad("Tags, anchors and aliases unsupported");
   if(text.StartsWith("}")||text.StartsWith("]")||text.Contains(": "))throw Bad("Malformed plain scalar");
   // A Unity GUID can look like an integer or an exponent with leading zeroes.
   if(field=="guid" && Regex.IsMatch(text,@"^[0-9a-fA-F]{32}$")){n.Value=text;return n;}
   if(text==""||text=="null"||text=="Null"||text=="NULL"||text=="~"){n.Kind="null";n.Value=null;}else if(text=="true"||text=="false")n.Value=text=="true";else {decimal number;if(Regex.IsMatch(text,@"^[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?$")&&Decimal.TryParse(text,NumberStyles.Float,CultureInfo.InvariantCulture,out number))n.Value=number;else n.Value=text;}return n;
  }
  string Key(string s) { s=s.Trim();if(s.Length==0||s=="<<"||s.StartsWith("!")||s.StartsWith("&")||s.StartsWith("*"))throw Bad("Unsupported key");return s.StartsWith("'")||s.StartsWith("\"")?Unquote(s):s; }
  static bool Closed(string s) {char q='\0';int nest=0;for(int i=0;i<s.Length;i++){char c=s[i];if(q!='\0'){if(c=='\\'&&q=='"'){i++;continue;}if(c==q){if(q=='\''&&i+1<s.Length&&s[i+1]=='\''){i++;continue;}q='\0';}continue;}if(c=='\''||c=='"')q=c;else if(c=='{'||c=='[')nest++;else if(c=='}'||c==']')nest--;}return q=='\0'&&nest==0;}
  Node Value(string text,int indent,int depth,string field=null) {
   text=StripComment(text.Trim());if((text.StartsWith("\"")||text.StartsWith("'")||text.StartsWith("{")||text.StartsWith("["))&&!Closed(text)){
    var continuation=new StringBuilder(text);while(!Closed(continuation.ToString())){
     if(pos>=lines.Length||lines[pos].StartsWith("---"))throw Bad("Unclosed multiline value");
     string next=lines[pos].Trim();
     // Unity can emit a standalone closing quote at column zero.
     bool closingQuote=(text[0]=='\''||text[0]=='"')&&next==text.Substring(0,1)&&Closed(continuation.ToString()+" "+next);
     if(!closingQuote&&next.Length>0&&Indent(lines[pos])<=indent)throw Bad("Unclosed multiline value");
     pos++;if(continuation.Length>0&&continuation[continuation.Length-1]=='\\'){continuation.Length--;continuation.Append(next);}else continuation.Append(next.Length==0?"\n":" "+next);
    }text=continuation.ToString();
   }
   if(Regex.IsMatch(text,@"^[|>][+-]?[1-9]?$")||Regex.IsMatch(text,@"^[|>][1-9][+-]?$$")) {
    bool fold=text[0]=='>';var parts=new List<string>();int contentIndent=-1;while(pos<lines.Length){string line=lines[pos];if(line.Trim().Length!=0&&Indent(line)<=indent)break;if(line.Trim().Length!=0&&contentIndent<0)contentIndent=Indent(line);if(line.Trim().Length!=0&&Indent(line)<contentIndent)throw Bad("Malformed multiline indentation");parts.Add(line.Trim().Length==0?"":line.Substring(contentIndent));pos++;}
    var b=new StringBuilder();for(int i=0;i<parts.Count;i++){b.Append(parts[i]);if(i<parts.Count-1)b.Append(fold&&parts[i].Length>0&&parts[i+1].Length>0?" ":"\n");}string v=b.ToString();if(parts.Count==0)v="";else if(text.Contains("-"))v=v.TrimEnd('\n');else if(!text.Contains("+"))v=v.TrimEnd('\n')+"\n";else v+="\n";Node n=New("scalar",depth);n.Value=v;n.Spelling=text;return n;
   }
   if(text.Length>0){Node n=Inline(text,depth,field);if(n.Kind=="scalar"&&!(text.StartsWith("'")||text.StartsWith("\""))){while(pos<lines.Length&&lines[pos].Trim().Length>0&&Indent(lines[pos])>indent){string continuation=lines[pos].Trim();if(Colon(continuation)>=0||continuation.StartsWith("- "))throw Bad("Unexpected scalar child");n.Value=Convert.ToString(n.Value,CultureInfo.InvariantCulture)+" "+continuation;n.Spelling+=" "+continuation;pos++;}}return n;}
   Skip();if(pos<lines.Length&&!lines[pos].StartsWith("---")&&(Indent(lines[pos])>indent||(Indent(lines[pos])==indent&&(lines[pos].TrimStart().StartsWith("- ")||lines[pos].Trim()=="-"))))return Block(Indent(lines[pos]),depth);
   return Inline("",depth);
  }
  void Pair(Node map,string text,int indent,int depth) {int c=Colon(text);if(c<0)throw Bad("Expected mapping key");string k=Key(text.Substring(0,c));if(map.Map.ContainsKey(k))throw Bad("Duplicate key");map.Map.Add(k,Value(text.Substring(c+1),indent,depth+1,k));}
  Node Block(int indent,int depth) {
   Skip();bool seq=lines[pos].TrimStart().StartsWith("- ")||lines[pos].Trim()=="-";Node n=New(seq?"sequence":"mapping",depth);if(seq)n.Items=new List<Node>();else n.Map=new Dictionary<string,Node>(StringComparer.Ordinal);
   while(pos<lines.Length){Skip();if(pos>=lines.Length||lines[pos].StartsWith("---")||Indent(lines[pos])<indent)break;if(Indent(lines[pos])!=indent)throw Bad("Unexpected indentation");string text=lines[pos].Substring(indent);bool dash=text.StartsWith("- ")||text=="-";if(seq!=dash)break;pos++;
    if(!seq){Pair(n,text,indent,depth);continue;}text=text.Length==1?"":text.Substring(2);if(Colon(text)>=0){Node item=New("mapping",depth+1);item.Map=new Dictionary<string,Node>(StringComparer.Ordinal);Pair(item,text,indent+2,depth+1);while(pos<lines.Length){Skip();if(pos>=lines.Length||lines[pos].StartsWith("---")||Indent(lines[pos])<=indent)break;if(Indent(lines[pos])!=indent+2)throw Bad("Malformed sequence mapping");string next=lines[pos].Substring(indent+2);pos++;Pair(item,next,indent+2,depth+1);}n.Items.Add(item);}else n.Items.Add(Value(text,indent,depth+1));
   }return n;
  }
  static void Flatten(Node n,string path,Dictionary<string,Node> fields) {
   if(n.Kind=="sequence" && (path.EndsWith(".m_PersistentCalls.m_Calls") || path=="m_Modification.m_Modifications") && n.Items.Count>0){for(int i=0;i<n.Items.Count;i++)fields[path+"["+i+"]"]=n.Items[i];}
   else if(n.Kind=="mapping"&&!n.Map.ContainsKey("fileID")){if(n.Map.Count==0)fields[path]=n;else foreach(var p in n.Map)Flatten(p.Value,path.Length==0?p.Key:path+"."+p.Key,fields);}else fields[path]=n;
  }
  public static string Text(Node n) {if(n==null)return null;if(n.Kind=="scalar")return Convert.ToString(n.Value,CultureInfo.InvariantCulture);if(n.Kind=="null")return null;if(n.Kind=="sequence"){var a=new List<string>();foreach(Node x in n.Items)a.Add(Canonical(x));return "["+String.Join(",",a.ToArray())+"]";}var b=new List<string>();foreach(var p in n.Map)b.Add(p.Key+": "+Canonical(p.Value));return "{"+String.Join(", ",b.ToArray())+"}";}
  public static string Canonical(Node n){if(n==null)return "missing";if(n.Kind=="scalar")return "scalar:"+n.Spelling+":"+Text(n);if(n.Kind=="null")return "null";if(n.Kind=="sequence")return Text(n);var keys=new List<string>(n.Map.Keys);keys.Sort(StringComparer.Ordinal);var a=new List<string>();foreach(string k in keys)a.Add(k+":"+Canonical(n.Map[k]));return "{"+String.Join(",",a.ToArray())+"}";}
  public static string Field(Record r,string key){Node n;return r.Fields.TryGetValue(key,out n)?Text(n):null;}
  public static string Ref(Node n){Node id;if(n!=null&&n.Map!=null&&n.Map.TryGetValue("fileID",out id))return Text(id);return null;}
  public static Node Select(Record record,string path) {
   Node current=record.Root;int i=0;while(i<path.Length){int start=i;while(i<path.Length&&path[i]!='.'&&path[i]!='[')i++;string key=path.Substring(start,i-start);if(key.Length>0){Node next;if(current==null||current.Map==null||!current.Map.TryGetValue(key,out next))return null;current=next;}
    while(i<path.Length&&path[i]=='['){int end=path.IndexOf(']',i);int index;if(end<0||!Int32.TryParse(path.Substring(i+1,end-i-1),out index)||current==null||current.Items==null||index<0||index>=current.Items.Count)return null;current=current.Items[index];i=end+1;}
    if(i<path.Length){if(path[i]!='.')return null;i++;}
   }return current;
  }
  static void CollectReferences(Node node,string path,Dictionary<string,Node> output) {
   if(node.Map!=null){if(node.Map.ContainsKey("fileID")){output[path]=node;return;}foreach(var entry in node.Map)CollectReferences(entry.Value,path.Length==0?entry.Key:path+"."+entry.Key,output);}
   else if(node.Items!=null){for(int i=0;i<node.Items.Count;i++)CollectReferences(node.Items[i],path+"["+i+"]",output);}
  }
  public static Dictionary<string,Node> References(Record record){var result=new Dictionary<string,Node>(StringComparer.Ordinal);CollectReferences(record.Root,"",result);return result;}
  public static Document Parse(byte[] bytes,int maxBytes,int maxDepth,int maxNodes) {
   var r=new Reader{doc=new Document(),maxDepth=maxDepth,maxNodes=maxNodes};try{if(bytes.Length>maxBytes)throw new Exception("Input byte budget exhausted");string text=new UTF8Encoding(false,true).GetString(bytes).TrimStart('\uFEFF');r.lines=text.Replace("\r\n","\n").Split('\n');
    for(int i=0;i<r.lines.Length;i++)if(Regex.IsMatch(r.lines[i],@"^(<<<<<<<|=======|>>>>>>>|\|\|\|\|\|\|\|)"))throw new Exception("Conflict markers at line "+(i+1));
    while(r.pos<r.lines.Length){r.Skip();if(r.pos>=r.lines.Length)break;if(r.lines[r.pos]=="%YAML 1.1"||r.lines[r.pos]=="%TAG !u! tag:unity3d.com,2011:"){r.pos++;continue;}Match h=Header.Match(r.lines[r.pos]);if(!h.Success)throw r.Bad("Expected Unity document header");var o=new Record{ClassID=h.Groups[1].Value,FileID=h.Groups[2].Value,Stripped=h.Groups[3].Success};if(r.doc.ByID.ContainsKey(o.FileID))throw r.Bad("Duplicate fileID");r.pos++;r.Skip();if(r.pos>=r.lines.Length)throw r.Bad("Missing document");Node wrapper=r.Block(0,0);if(wrapper.Map==null||wrapper.Map.Count!=1)throw r.Bad("Expected one Unity class root");foreach(var p in wrapper.Map){o.Class=p.Key;o.Root=p.Value;}if(o.Root.Map==null)throw r.Bad("Expected class mapping");Flatten(o.Root,"",o.Fields);o.Name=Field(o,"m_Name");Node owner,parent;o.Owner=o.Fields.TryGetValue("m_GameObject",out owner)?Ref(owner):null;o.Parent=o.Fields.TryGetValue("m_Father",out parent)?Ref(parent):null;r.doc.Objects.Add(o);r.doc.ByID.Add(o.FileID,o);if(o.Owner!=null&&(o.Class=="Transform"||o.Class=="RectTransform")){if(r.doc.TransformByOwner.ContainsKey(o.Owner))r.doc.Warnings.Add("Ambiguous authored Transform owner");else r.doc.TransformByOwner.Add(o.Owner,o);}
    }
    if(r.doc.Objects.Count==0)throw new Exception("No Unity documents found");
   }catch(Exception e){r.doc.Complete=false;r.doc.Warnings.Add(e.Message.Length>160?e.Message.Substring(0,160):e.Message);}r.doc.Nodes=r.nodes;return r.doc;
  }
 }
}
