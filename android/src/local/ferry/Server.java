package local.ferry;
import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;
import java.util.concurrent.*;
import javax.net.ssl.*;

public final class Server implements Closeable {
  public interface Listener {
    boolean approve(String client) throws Exception;
    void changed(File f);
    default void completed(String name,boolean sent,long bytes){}
    default void pairedByCable(){}
    default void progress(String phase,long usb,long wifi,int available){}
  }
  static final int MAX=8*1024*1024;
  final File root;
  final String model, marker;
  final SSLServerSocket server;
  final Listener listener;
  final Set<Socket> clients=ConcurrentHashMap.newKeySet();
  final ExecutorService workers=Executors.newFixedThreadPool(4);
  volatile String authorized;
  volatile boolean closed;

  public Server(SSLContext context, InetAddress bind,File root,String model,String marker,Listener listener)throws Exception{
    this.root=root.getCanonicalFile();this.model=model;this.marker=marker;this.listener=listener;
    server=(SSLServerSocket)context.getServerSocketFactory().createServerSocket(48371,6,bind);
    server.setEnabledProtocols(new String[]{"TLSv1.3","TLSv1.2"});
  }
  public void serve(){
    while(!closed)try{
      Socket client=server.accept();
      if(closed || clients.size()>=4){client.close();continue;}
      clients.add(client);
      workers.execute(()->{
        try(Socket s=client){
          s.setSoTimeout(120000);s.setTcpNoDelay(true);
          DataInputStream in=new DataInputStream(new BufferedInputStream(s.getInputStream(),65536));
          DataOutputStream out=new DataOutputStream(new BufferedOutputStream(s.getOutputStream(),65536));
          while(!closed){
            int length=in.readInt();
            if(length<=0||length>32768)break;
            String[] fields=new String(read(in,length),StandardCharsets.UTF_8).split("\n",-1);
            if(fields.length!=6)break;
            try{
              if(!allow(fields[1],fields[0].equals("cable")))throw new IOException("Approve Twinport on the phone.");
              byte[] data=request(fields,in);
              out.writeInt(data.length);out.write(data);out.flush();
            }catch(Exception e){
              byte[] msg=utf(e.getMessage()==null?"Phone request failed":e.getMessage());
              out.writeInt(-msg.length);out.write(msg);out.flush();break;
            }
          }
        }catch(Exception ignored){}finally{clients.remove(client);}
      });
    }catch(Exception e){if(closed)return;}
  }
  static String approvalCode(String fingerprint,String token)throws Exception{
    byte[] hash=MessageDigest.getInstance("SHA-256").digest(utf(fingerprint+token));
    return String.format(Locale.US,"%04d",(((hash[0]&255)<<16)|((hash[1]&255)<<8)|(hash[2]&255))%10000);
  }
  private synchronized boolean allow(String token,boolean cable)throws Exception{
    if(!token.matches("[a-fA-F0-9]{64}"))return false;
    if(cable){
      // Only the Mac with write access to this phone can return the current session proof.
      String proof=hex(MessageDigest.getInstance("SHA-256").digest(utf(marker+token)));
      File receipt=new File(root,"Download/Ferry-USB-"+proof+".txt");
      if(closed || !receipt.isFile() || receipt.length()!=64 ||
         !Arrays.equals(Files.readAllBytes(receipt.toPath()),utf(proof)))return false;
      if(!receipt.delete())return false;
      listener.changed(receipt);
      authorized=token;
      listener.pairedByCable();
    }else if(authorized==null && listener.approve(token) && !closed)authorized=token;
    return !closed && token.equals(authorized);
  }
  public static String hex(byte[] bytes){
    StringBuilder s=new StringBuilder();for(byte b:bytes)s.append(String.format(Locale.US,"%02x",b&255));return s.toString();
  }
  static byte[] utf(String s){return s.getBytes(StandardCharsets.UTF_8);}
  static byte[] read(DataInputStream in,int n)throws IOException{byte[] bytes=new byte[n];in.readFully(bytes);return bytes;}
  static String decode(String text){return new String(Base64.getDecoder().decode(text),StandardCharsets.UTF_8);}
  File resolve(String encoded)throws IOException{
    String path=decode(encoded);
    if(path.isEmpty())return root;
    File f=root;
    for(String part:path.split("/",-1)){
      if(part.isEmpty()||part.equals(".")||part.equals("..")||part.indexOf(0)>=0)throw new IOException("Invalid path");
      f=new File(f,part);
      if(Files.isSymbolicLink(f.toPath()))throw new IOException("Links are not supported");
    }
    if(!f.getCanonicalPath().startsWith(root.getPath()+"/"))throw new IOException("Outside shared storage");
    return f;
  }
  byte[] request(String[] a,DataInputStream in)throws Exception{
    File f=resolve(a[2]);
    long pos=Long.parseLong(a[4]);int count=Integer.parseInt(a[5]);
    if(pos<0||count<0||count>MAX)throw new IOException("Invalid byte range");
    if(f.equals(root)&&!Arrays.asList("list","hello","cable","status").contains(a[0]))throw new IOException("Protected folder");
    if(!a[3].isEmpty() && Arrays.asList("hello","read","write","hash","status").contains(a[0])){
      String[] info=decode(a[3]).split(",");
      // The Mac reports completion only after publishing the verified file.
      if(a[0].equals("status") && info.length==4 && (info[0].equals("sent") || info[0].equals("received"))){
        if(!f.equals(root))listener.completed(f.getName(),info[0].equals("sent"),pos);
        return new byte[0];
      }
      if(info.length==4)listener.progress(info[0],Long.parseLong(info[1]),Long.parseLong(info[2]),Integer.parseInt(info[3]));
    }
    switch(a[0]){
      case "status":return new byte[0];
      case "cable":
      case "hello":return utf(model+"\n"+marker);
      case "list":{
        File[] items=f.listFiles();if(items==null)throw new IOException("Cannot read this folder.");
        StringBuilder text=new StringBuilder();
        for(File file:items){
          if(file.getName().equals(marker)||Files.isSymbolicLink(file.toPath()))continue;
          boolean directory=file.isDirectory();
          if(!directory&&!file.isFile())continue;
          text.append(directory?"d ":"f ").append(directory?0:file.length()).append(" ")
            .append(Base64.getEncoder().encodeToString(utf(file.getName()))).append("\n");
        }
        return utf(text.toString());
      }
      case "mkdir":if(!f.mkdir())throw new IOException("Cannot create folder.");break;
      case "create":if(!f.createNewFile())throw new IOException("File already exists.");break;
      case "read":try(RandomAccessFile file=new RandomAccessFile(f,"r")){
        file.seek(pos);byte[] data=new byte[count];file.readFully(data);return data;
      }
      case "write":
        if(!f.isFile()||!f.getName().matches("Ferry-[A-Fa-f0-9-]+[.]part"))throw new IOException("Missing temporary file.");
        byte[] bytes=read(in,count);
        try(RandomAccessFile file=new RandomAccessFile(f,"rw")){file.seek(pos);file.write(bytes);}return new byte[0];
      case "hash":{
        MessageDigest hash=MessageDigest.getInstance("SHA-256");
        try(InputStream file=new FileInputStream(f)){
          byte[] b=new byte[524288];int n;
          while(!closed&&(n=file.read(b))!=-1)hash.update(b,0,n);
        }
        return utf(hex(hash.digest()));
      }
      case "move":{
        File dest=resolve(a[3]);
        if(!f.getParentFile().equals(dest.getParentFile())||dest.exists())throw new IOException("Destination already exists.");
        Files.move(f.toPath(),dest.toPath());listener.changed(dest);break;
      }
      case "remove":
        if(f.isDirectory())Files.walkFileTree(f.toPath(),new SimpleFileVisitor<Path>(){
          public FileVisitResult visitFile(Path path,java.nio.file.attribute.BasicFileAttributes attrs)throws IOException{Files.delete(path);return FileVisitResult.CONTINUE;}
          public FileVisitResult postVisitDirectory(Path path,IOException e)throws IOException{if(e!=null)throw e;Files.delete(path);return FileVisitResult.CONTINUE;}
        });else Files.delete(f.toPath());
        break;
      default:throw new IOException("Unknown request.");
    }
    listener.changed(f);return new byte[0];
  }
  public void close(){
    closed=true;
    try{server.close();}catch(Exception ignored){}
    for(Socket s:clients)try{s.close();}catch(Exception ignored){}
    workers.shutdownNow();
  }
}
