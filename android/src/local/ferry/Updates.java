package local.ferry;

import android.app.DownloadManager;
import android.content.Context;
import android.net.Uri;
import android.os.Environment;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import org.json.*;

final class Updates {
  static final String REPO="Swastikdan/twinport";
  static final String APK="Twinport.apk";
  final String version;
  final Uri url;

  private Updates(String version, Uri url){
    this.version=version;
    this.url=url;
  }

  static boolean newer(String candidate,String installed)throws IOException{
    if(!candidate.matches("[0-9]{1,9}([.][0-9]{1,9}){1,2}"))
      throw new IOException("Unexpected release version.");
    String[] a=candidate.split("[.]"), b=installed.split("[.]");
    for(int i=0;i<3;i++){
      int x=i<a.length?Integer.parseInt(a[i]):0;
      int y=i<b.length?Integer.parseInt(b[i]):0;
      if(x!=y)return x>y;
    }
    return false;
  }

  static Updates latest(String installed)throws Exception{
    URL endpoint=new URL("https://api.github.com/repos/"+REPO+"/releases/latest");
    HttpURLConnection connection=(HttpURLConnection)endpoint.openConnection();
    connection.setConnectTimeout(10000);
    connection.setReadTimeout(15000);
    connection.setRequestProperty("User-Agent","Twinport-Android/"+installed);
    connection.setRequestProperty("Accept","application/vnd.github+json");
    JSONObject release;
    try{
      int code=connection.getResponseCode();
      if(code!=200)throw new IOException("GitHub returned HTTP "+code+". Try again later.");
      try(InputStream in=connection.getInputStream()){
        ByteArrayOutputStream data=new ByteArrayOutputStream();
        byte[] buf=new byte[8192];
        int n;
        while((n=in.read(buf))!=-1){
          if(data.size()+n>2097152)throw new IOException("Release details too large.");
          data.write(buf,0,n);
        }
        release=new JSONObject(data.toString(StandardCharsets.UTF_8.name()));
      }
    }finally{connection.disconnect();}
    String version=release.getString("tag_name").replaceFirst("^[vV]","");
    if(!newer(version,installed))return null;
    JSONArray assets=release.getJSONArray("assets");
    for(int i=0;i<assets.length();i++){
      JSONObject asset=assets.getJSONObject(i);
      if(!APK.equals(asset.getString("name")))continue;
      String url=asset.getString("browser_download_url");
      if(url.startsWith("https://github.com/"+REPO+"/releases/download/") && url.endsWith("/"+APK))
        return new Updates(version,Uri.parse(url));
    }
    throw new IOException("Twinport "+version+" has no Android download yet.");
  }

  void download(Context context)throws IOException{
    File folder=Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS);
    if(new File(folder,APK).exists())throw new IOException("Move or delete Twinport.apk in Downloads first.");
    DownloadManager.Request request=new DownloadManager.Request(url)
      .setTitle("Twinport "+version)
      .setMimeType("application/vnd.android.package-archive")
      .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS,APK)
      .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED);
    context.getSystemService(DownloadManager.class).enqueue(request);
  }
}
