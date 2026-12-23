// PSYamlTUI job host.
// Compiled the first time a background (async) menu item starts. Each thread job
// gets its own JobHost, so anything in the job that asks the user a question
// (Read-Host, Get-Credential, pause, "Are you sure?" confirmations, a mandatory
// parameter of a command called inside the job) does not fail: the job thread
// waits, and the menu, on its own thread, sees the question in Pending, asks the
// user, and passes the answer back with Answer().
//
// Written for the C# 5 compiler that Add-Type uses in Windows PowerShell 5.1.

using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Host;
using System.Security;
using System.Threading;

namespace PSYamlTUI
{
    // One value a Prompt asks for (Read-Host, pause, a mandatory parameter).
    public sealed class JobPromptField
    {
        public string Name;
        public string Label;
        public string HelpMessage;
        // Full name of the type asked for, e.g. System.String, System.Int32[].
        public string TypeName;
        public bool IsSecure;
        public bool IsCredential;
        public bool IsArray;
    }

    public sealed class JobPromptChoice
    {
        public string Label;
        public string HelpMessage;
    }

    // A question a job is waiting on.
    //   Kind = Fields      Prompt(): one answer per field, as a Hashtable keyed by Name
    //          Line        ReadLine(): a string
    //          SecureLine  ReadLineAsSecureString(): a SecureString
    //          Credential  PromptForCredential(): a PSCredential
    //          Choice      PromptForChoice(): the index of the choice
    public sealed class JobPromptRequest
    {
        public string Kind;
        public string Caption;
        public string Message;
        public JobPromptField[] Fields;
        public JobPromptChoice[] Choices;
        public int DefaultChoice;
        public string UserName;
        public string TargetName;
        public DateTime Asked;

        internal bool Answered;
        internal object Value;
    }

    public sealed class JobHostUserInterface : PSHostUserInterface
    {
        private readonly object gate = new object();
        private JobPromptRequest pending;
        private bool stopped;
        private bool detached;
        private int asked;

        // The question the job is waiting on, or null.
        public JobPromptRequest Pending
        {
            get { lock (gate) { return pending; } }
        }

        // How many questions the job has asked so far.
        public int AskedCount
        {
            get { lock (gate) { return asked; } }
        }

        // Gives the answer to the question the job is waiting on. False when that
        // question is no longer pending (answered already, or the job was stopped).
        public bool Answer(JobPromptRequest request, object value)
        {
            lock (gate)
            {
                if (request == null || !object.ReferenceEquals(pending, request)) { return false; }
                request.Value = value;
                request.Answered = true;
                pending = null;
                Monitor.PulseAll(gate);
                return true;
            }
        }

        // The job is being stopped: a pending question and any later one end the
        // job's pipeline, so the stop is not held up by a question.
        public void Stop()
        {
            lock (gate)
            {
                stopped = true;
                Monitor.PulseAll(gate);
            }
        }

        // The menu has closed (or opened again): while detached nobody can answer,
        // so a pending question and any new one fail the job with a clear message.
        public void SetDetached(bool value)
        {
            lock (gate)
            {
                detached = value;
                Monitor.PulseAll(gate);
            }
        }

        public bool IsDetached
        {
            get { lock (gate) { return detached; } }
        }

        private object Ask(JobPromptRequest request)
        {
            request.Asked = DateTime.Now;
            lock (gate)
            {
                ThrowIfUnanswerable(request);
                asked++;
                pending = request;
                while (!request.Answered && !stopped && !detached)
                {
                    Monitor.Wait(gate);
                }
                if (!request.Answered)
                {
                    if (object.ReferenceEquals(pending, request)) { pending = null; }
                    ThrowIfUnanswerable(request);
                }
                return request.Value;
            }
        }

        private void ThrowIfUnanswerable(JobPromptRequest request)
        {
            if (stopped)
            {
                throw new PipelineStoppedException();
            }
            if (detached)
            {
                string what = Describe(request);
                // ActionPreferenceStopException ends the whole script, as an error
                // with -ErrorAction Stop does (a try/catch in the script can still
                // catch it). Any other exception from a host call only ends the one
                // statement: Read-Host would return nothing and the script go on.
                throw new ActionPreferenceStopException(
                    "This background job asked for input" + what + " after the menu closed, so nobody could answer. " +
                    "Open the menu with Start-Menu while the job runs to answer its questions, or supply the value in the item's params.");
            }
        }

        private static string Describe(JobPromptRequest request)
        {
            if (request.Fields != null && request.Fields.Length > 0 && !string.IsNullOrEmpty(request.Fields[0].Label))
            {
                return " ('" + request.Fields[0].Label + "')";
            }
            if (!string.IsNullOrEmpty(request.Message)) { return " ('" + request.Message + "')"; }
            if (!string.IsNullOrEmpty(request.Caption)) { return " ('" + request.Caption + "')"; }
            return "";
        }

        public override PSHostRawUserInterface RawUI
        {
            get { return null; }
        }

        public override string ReadLine()
        {
            JobPromptRequest r = new JobPromptRequest();
            r.Kind = "Line";
            return (string)Ask(r);
        }

        public override SecureString ReadLineAsSecureString()
        {
            JobPromptRequest r = new JobPromptRequest();
            r.Kind = "SecureLine";
            return (SecureString)Ask(r);
        }

        public override Dictionary<string, PSObject> Prompt(string caption, string message, Collection<FieldDescription> descriptions)
        {
            if (descriptions == null) { throw new ArgumentNullException("descriptions"); }
            JobPromptRequest r = new JobPromptRequest();
            r.Kind = "Fields";
            r.Caption = caption;
            r.Message = message;
            List<JobPromptField> fields = new List<JobPromptField>();
            foreach (FieldDescription d in descriptions)
            {
                JobPromptField f = new JobPromptField();
                f.Name = d.Name;
                f.Label = string.IsNullOrEmpty(d.Label) ? d.Name : d.Label;
                f.HelpMessage = d.HelpMessage;
                f.TypeName = string.IsNullOrEmpty(d.ParameterTypeFullName) ? typeof(string).FullName : d.ParameterTypeFullName;
                f.IsArray = f.TypeName.EndsWith("[]", StringComparison.Ordinal);
                string single = f.IsArray ? f.TypeName.Substring(0, f.TypeName.Length - 2) : f.TypeName;
                f.IsSecure = single == typeof(SecureString).FullName;
                f.IsCredential = single == typeof(PSCredential).FullName;
                fields.Add(f);
            }
            r.Fields = fields.ToArray();

            System.Collections.IDictionary answers = Ask(r) as System.Collections.IDictionary;
            Dictionary<string, PSObject> result = new Dictionary<string, PSObject>();
            foreach (JobPromptField f in r.Fields)
            {
                object value = (answers != null && answers.Contains(f.Name)) ? answers[f.Name] : null;
                result[f.Name] = value == null ? null : PSObject.AsPSObject(value);
            }
            return result;
        }

        public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName)
        {
            JobPromptRequest r = new JobPromptRequest();
            r.Kind = "Credential";
            r.Caption = caption;
            r.Message = message;
            r.UserName = userName;
            r.TargetName = targetName;
            return (PSCredential)Ask(r);
        }

        public override PSCredential PromptForCredential(string caption, string message, string userName, string targetName,
            PSCredentialTypes allowedCredentialTypes, PSCredentialUIOptions options)
        {
            return PromptForCredential(caption, message, userName, targetName);
        }

        public override int PromptForChoice(string caption, string message, Collection<ChoiceDescription> choices, int defaultChoice)
        {
            if (choices == null || choices.Count == 0) { throw new ArgumentException("No choices to choose from.", "choices"); }
            JobPromptRequest r = new JobPromptRequest();
            r.Kind = "Choice";
            r.Caption = caption;
            r.Message = message;
            r.DefaultChoice = defaultChoice;
            List<JobPromptChoice> list = new List<JobPromptChoice>();
            foreach (ChoiceDescription c in choices)
            {
                JobPromptChoice item = new JobPromptChoice();
                item.Label = c.Label;
                item.HelpMessage = c.HelpMessage;
                list.Add(item);
            }
            r.Choices = list.ToArray();
            return Convert.ToInt32(Ask(r), CultureInfo.InvariantCulture);
        }

        // Write-Host text also reaches the job's information stream, which is what
        // the jobs screen shows, so what the host is given here is not kept.
        public override void Write(string value) { }
        public override void Write(ConsoleColor foregroundColor, ConsoleColor backgroundColor, string value) { }
        public override void WriteLine(string value) { }
        public override void WriteErrorLine(string value) { }
        public override void WriteDebugLine(string message) { }
        public override void WriteProgress(long sourceId, ProgressRecord record) { }
        public override void WriteVerboseLine(string message) { }
        public override void WriteWarningLine(string message) { }
    }

    public sealed class JobHost : PSHost
    {
        // Raised when this file changes in a way the module depends on, so an
        // older compiled copy in the same session can be detected.
        public const int Revision = 1;

        private readonly Guid id = Guid.NewGuid();
        private readonly JobHostUserInterface ui = new JobHostUserInterface();
        private readonly CultureInfo culture = Thread.CurrentThread.CurrentCulture;
        private readonly CultureInfo uiCulture = Thread.CurrentThread.CurrentUICulture;

        public JobHostUserInterface JobUI { get { return ui; } }

        public override string Name { get { return "PSYamlTUI Job Host"; } }
        public override Version Version { get { return new Version(1, 0); } }
        public override Guid InstanceId { get { return id; } }
        public override PSHostUserInterface UI { get { return ui; } }
        public override CultureInfo CurrentCulture { get { return culture; } }
        public override CultureInfo CurrentUICulture { get { return uiCulture; } }
        public override void SetShouldExit(int exitCode) { }
        public override void EnterNestedPrompt()
        {
            throw new NotSupportedException("A background job cannot open a nested prompt (Suspend).");
        }
        public override void ExitNestedPrompt()
        {
            throw new NotSupportedException("A background job cannot open a nested prompt (Suspend).");
        }
        public override void NotifyBeginApplication() { }
        public override void NotifyEndApplication() { }
    }
}
