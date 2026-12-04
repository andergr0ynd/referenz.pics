namespace Referenz.Desktop;

static class Program
{
    /// <summary>
    ///  The main entry point for the application.
    /// </summary>
    [STAThread]
    static void Main(string[] args)
    {
        // To customize application configuration such as set high DPI settings or default font,
        // see https://aka.ms/applicationconfiguration.
        if(args.Contains("--self-test")) {
            if(!Rules.Site("https://referenz.pics/upload")||Rules.Site("https://referenz.pics.evil.test/")||Rules.Site("https://referenz.pics@evil.test/")||Rules.Site("https://referenz.pics:444/upload")||Rules.Web("javascript:alert(1)")||Rules.Web("file:///C:/Windows"))throw new Exception("URL validation failed");
            File.WriteAllText(Path.Combine(AppContext.BaseDirectory,"self-test.txt"),"6 URL checks passed");return;
        }
        ApplicationConfiguration.Initialize();
        Application.Run(new MainWindow(args.Contains("--smoke-test")));
    }    
}
