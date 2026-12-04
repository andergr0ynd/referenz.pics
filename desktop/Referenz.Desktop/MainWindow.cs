using System.Diagnostics;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace Referenz.Desktop;

internal static class Rules
{
    public static bool Web(string value) => Uri.TryCreate(value,UriKind.Absolute,out var u) && u.Scheme=="https" && string.IsNullOrEmpty(u.UserInfo);
    public static bool Site(string value) => Web(value) && new Uri(value).Port==443 && new Uri(value).Host.Equals("referenz.pics",StringComparison.OrdinalIgnoreCase);
}
public sealed class MainWindow : Form
{
    readonly TabControl tabs=new(){Dock=DockStyle.Fill};
    readonly WebView2 site=new(){Dock=DockStyle.Fill};
    readonly Label status=new(){Dock=DockStyle.Bottom,Height=36,Padding=new(8),Text="Ctrl+Shift+F8 — снимок активного окна. Сначала войдите на сайт."};
    readonly string dataDir=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"ReferenzPics");
    readonly bool smoke;
    CoreWebView2Environment? environment;
    bool ready,capturing,registered,closing,preparingFile;
    const int HotkeyId=371;
    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr hwnd,int id,uint modifiers,uint key);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr hwnd,int id);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd,out Rect rect);
    [StructLayout(LayoutKind.Sequential)] struct Rect {public int Left,Top,Right,Bottom;}
    public MainWindow(bool smokeTest=false)
    {
        smoke=smokeTest;Text="referenz.pics — Desktop";Width=1180;Height=820;MinimumSize=new(760,560);StartPosition=FormStartPosition.CenterScreen;
        BackColor=Color.FromArgb(18,18,21);ForeColor=Color.White;
        var bar=new FlowLayoutPanel{Dock=DockStyle.Top,AutoSize=true,Padding=new(8),BackColor=Color.FromArgb(28,28,32)};
        void Button(string text,Action action){var b=new Button{Text=text,AutoSize=true,BackColor=Color.FromArgb(45,45,50),ForeColor=Color.White,FlatStyle=FlatStyle.Flat};b.Click+=(_,_)=>action();bar.Controls.Add(b);}
        Button("Сайт",()=>Navigate("/"));Button("Снимки и альбомы",()=>Navigate("/inbox"));Button("Настройки",()=>Navigate("/settings"));Button("Загрузить",()=>Navigate("/upload"));
        Button("Снимок через 3 с",()=>CaptureLater());Button("←",()=>{if(Active()?.CanGoBack==true)Active()!.GoBack();});Button("Обновить",()=>Active()?.Reload());
        Button("Arizona",()=>OpenTab("Arizona","https://forum.arizona-rp.com/"));Button("Blast.hk",()=>OpenTab("Blast.hk","https://www.blast.hk/"));Button("Rodina",()=>OpenTab("Rodina","https://forum.rodina-rp.com/"));Button("Radmir",()=>OpenTab("Radmir","https://forum.radmir.games/"));
        Button("Закрыть вкладку",()=>{if(tabs.SelectedIndex>0){var t=tabs.SelectedTab!;tabs.TabPages.Remove(t);t.Dispose();}});
        Button("GitHub",()=>External("https://github.com/andergr0ynd/referenz.pics"));
        var home=new TabPage("referenz.pics");home.Controls.Add(site);tabs.TabPages.Add(home);Controls.Add(tabs);Controls.Add(status);Controls.Add(bar);
        Shown+=async(_,_)=>await Initialize();FormClosed+=(_,_)=>{closing=true;if(registered)UnregisterHotKey(Handle,HotkeyId);};
        if(smoke){Opacity=0;ShowInTaskbar=false;}
    }
    WebView2? Active()=>tabs.SelectedTab?.Controls.OfType<WebView2>().FirstOrDefault();
    async Task Initialize()
    {
        try{
            Directory.CreateDirectory(dataDir);environment=await CoreWebView2Environment.CreateAsync(null,Path.Combine(dataDir,smoke?"SmokeBrowser":"Browser"));await Setup(site);ready=true;
            if(smoke){
                site.CoreWebView2.AddWebResourceRequestedFilter("https://referenz.pics/*",CoreWebView2WebResourceContext.All);
                site.CoreWebView2.WebResourceRequested+=(_,e)=>e.Response=environment.CreateWebResourceResponse(new MemoryStream(System.Text.Encoding.UTF8.GetBytes("<!doctype html><input type='file' onchange=\"document.title='selected'\">")),200,"OK","Content-Type: text/html");
                var testFile=Path.Combine(dataDir,"smoke-image.png");using(var image=new Bitmap(1,1))image.Save(testFile,ImageFormat.Png);
                Navigate("/upload");await PrepareFile(testFile);
                var title=await site.CoreWebView2.ExecuteScriptAsync("document.title");
                if(title!="\"selected\"")throw new Exception("File selection integration failed");
                File.Delete(testFile);File.WriteAllText(Path.Combine(dataDir,"smoke-test.txt"),"WebView2 initialization and native file selection/change event verified (local mock; no network uploads)");Close();return;
            }
            Navigate("/");registered=RegisterHotKey(Handle,HotkeyId,0x4000|0x2|0x4,(uint)Keys.F8);
            if(!registered)status.Text="Ctrl+Shift+F8 занята. Используйте кнопку «Снимок через 3 с».";
        }catch(Exception e){if(smoke){File.WriteAllText(Path.Combine(dataDir,"smoke-test.txt"),e.Message);Environment.ExitCode=1;Close();}else MessageBox.Show("Не удалось запустить браузер. Нужен Microsoft Edge WebView2 Runtime.\n"+e.Message,Text);}
    }
    async Task Setup(WebView2 browser)
    {
        await browser.EnsureCoreWebView2Async(environment);browser.CoreWebView2.Settings.IsWebMessageEnabled=false;
        browser.CoreWebView2.Settings.IsPasswordAutosaveEnabled=false;
        browser.CoreWebView2.Settings.IsGeneralAutofillEnabled=false;
        browser.CoreWebView2.PermissionRequested+=(_,e)=>e.State=CoreWebView2PermissionState.Deny;
        if(browser==site) browser.CoreWebView2.NavigationStarting+=(_,e)=>{if(preparingFile&&(!Rules.Site(e.Uri)||new Uri(e.Uri).AbsolutePath!="/upload"))e.Cancel=true;};
        browser.CoreWebView2.NavigationStarting+=(_,e)=>{if(e.Uri!="about:blank"&&!Rules.Web(e.Uri)){e.Cancel=true;if(Uri.TryCreate(e.Uri,UriKind.Absolute,out var u)&&u.Scheme is "tg" or "mailto")External(e.Uri);}};
        browser.CoreWebView2.NewWindowRequested+=async(_,e)=>{
            using var defer=e.GetDeferral();e.Handled=true;if(!Rules.Web(e.Uri)&&e.Uri!="about:blank")return;
            var popup=new Form{Text="referenz.pics — вход / ссылка",Width=950,Height=760};var view=new WebView2{Dock=DockStyle.Fill};popup.Controls.Add(view);
            try{await Setup(view);e.NewWindow=view.CoreWebView2;popup.Show(this);}catch(Exception ex){popup.Dispose();status.Text=ex.Message;}
        };
        browser.CoreWebView2.ProcessFailed+=(_,_)=>{if(!closing)status.Text="Браузер завершился. Перезапустите приложение; игра работает отдельно.";};
    }
    void Navigate(string path){if(ready){tabs.SelectedIndex=0;site.CoreWebView2.Navigate("https://referenz.pics"+path);}}
    async void OpenTab(string title,string url)
    {
        if(!ready)return;var old=tabs.TabPages.Cast<TabPage>().FirstOrDefault(t=>t.Text==title);if(old!=null){tabs.SelectedTab=old;return;}
        var tab=new TabPage(title);var view=new WebView2{Dock=DockStyle.Fill};tab.Controls.Add(view);tabs.TabPages.Add(tab);tabs.SelectedTab=tab;
        try{await Setup(view);view.CoreWebView2.Navigate(url);}catch(Exception e){status.Text=e.Message;tabs.TabPages.Remove(tab);tab.Dispose();}
    }
    static void External(string url){if(Rules.Web(url)||Uri.TryCreate(url,UriKind.Absolute,out var u)&&u.Scheme is "tg" or "mailto")try{Process.Start(new ProcessStartInfo(url){UseShellExecute=true});}catch{}}
    async void CaptureLater(){if(capturing)return;status.Text="Переключитесь на окно игры — снимок через 3 секунды…";await Task.Delay(3000);if(!closing)CaptureWindow();}
    protected override void WndProc(ref Message m){if(m.Msg==0x312&&m.WParam.ToInt32()==HotkeyId){CaptureWindow();return;}base.WndProc(ref m);}
    async void CaptureWindow()
    {
        if(!ready||capturing)return;capturing=true;
        try{
            var hwnd=GetForegroundWindow();GetWindowThreadProcessId(hwnd,out var pid);
            if(hwnd==IntPtr.Zero||pid==Environment.ProcessId||IsIconic(hwnd)||!GetWindowRect(hwnd,out var r))throw new Exception("Сначала сделайте окно игры активным.");
            var area=Rectangle.Intersect(new Rectangle(r.Left,r.Top,r.Right-r.Left,r.Bottom-r.Top),SystemInformation.VirtualScreen);
            if(area.Width<64||area.Height<64||(long)area.Width*area.Height>33000000)throw new Exception("Недопустимый размер окна.");
            using var bitmap=new Bitmap(area.Width,area.Height);using(var g=Graphics.FromImage(bitmap))g.CopyFromScreen(area.Location,Point.Empty,area.Size);
            var folder=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyPictures),"referenz.pics");Directory.CreateDirectory(folder);
            var file=Path.Combine(folder,$"capture-{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}.png");bitmap.Save(file,ImageFormat.Png);
            if(WindowState==FormWindowState.Minimized)WindowState=FormWindowState.Normal;Activate();
            using var preview=new Form{Text="Снимок сохранён локально. Подготовить загрузку?",Width=850,Height=600,StartPosition=FormStartPosition.CenterParent};
            var picture=new PictureBox{Dock=DockStyle.Fill,Image=bitmap,SizeMode=PictureBoxSizeMode.Zoom};var buttons=new FlowLayoutPanel{Dock=DockStyle.Bottom,Height=46};
            buttons.Controls.Add(new Button{Text="На сайт",DialogResult=DialogResult.OK,AutoSize=true});buttons.Controls.Add(new Button{Text="Оставить локально",DialogResult=DialogResult.Cancel,AutoSize=true});preview.Controls.Add(picture);preview.Controls.Add(buttons);
            if(preview.ShowDialog(this)==DialogResult.OK){Navigate("/upload");await PrepareFile(file);}
            else status.Text="Сохранено локально: "+file;
        }catch(Exception e){status.Text=e.Message;}finally{capturing=false;}
    }
    async Task PrepareFile(string file)
    {
        try{
            for(int i=0;i<30&&!closing;i++){
                await Task.Delay(500);
                if(!Rules.Site(site.Source?.ToString()??"")||site.Source!.AbsolutePath!="/upload")continue;
                preparingFile=true;
                using var doc=JsonDocument.Parse(await site.CoreWebView2.CallDevToolsProtocolMethodAsync("DOM.getDocument","{}"));
                int root=doc.RootElement.GetProperty("root").GetProperty("nodeId").GetInt32();
                using var found=JsonDocument.Parse(await site.CoreWebView2.CallDevToolsProtocolMethodAsync("DOM.querySelector",JsonSerializer.Serialize(new{nodeId=root,selector="input[type=file]"})));
                int node=found.RootElement.GetProperty("nodeId").GetInt32();if(node==0)continue;
                if(!Rules.Site(site.Source?.ToString()??"")||site.Source!.AbsolutePath!="/upload")break;
                await site.CoreWebView2.CallDevToolsProtocolMethodAsync("DOM.setFileInputFiles",JsonSerializer.Serialize(new{nodeId=node,files=new[]{file}}));
                status.Text="Снимок выбран. Нажмите кнопку загрузки на сайте, чтобы отправить.";return;
            }
            status.Text="Войдите на сайт, затем выберите сохранённый снимок: "+file;
        }finally{preparingFile=false;}
    }
}
