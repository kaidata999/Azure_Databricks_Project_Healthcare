param([string]$Html, [string]$Docx, [string]$Pdf)
$ErrorActionPreference = 'Stop'
$word = New-Object -ComObject Word.Application
$word.Visible = $false
$word.DisplayAlerts = 0
try {
    $doc = $word.Documents.Open($Html, $false, $true)
    $word.ActiveWindow.View.Type = 3                     # print layout
    $ps = $doc.PageSetup
    $ps.PaperSize = 7                                    # A4
    $ps.TopMargin = $word.CentimetersToPoints(2); $ps.BottomMargin = $word.CentimetersToPoints(2)
    $ps.LeftMargin = $word.CentimetersToPoints(2); $ps.RightMargin = $word.CentimetersToPoints(2)

    # Code blocks: single spacing, no gap between lines
    try {
        $pf = $doc.Styles.Item('HTML Preformatted').ParagraphFormat
        $pf.SpaceBefore = 0; $pf.SpaceAfter = 0; $pf.LineSpacingRule = 0
    } catch { Write-Warning "Could not restyle code blocks: $($_.Exception.Message)" }

    # Table of contents in place of the [[TOC]] marker
    $find = $doc.Content.Find
    if ($find.Execute('[[TOC]]')) {
        $r = $find.Parent
        $r.Text = ''
        [void]$doc.TablesOfContents.Add($r, $true, 1, 2)
    }
    # Page numbers in the footer (centre)
    [void]$doc.Sections.Item(1).Footers.Item(1).PageNumbers.Add(1, $true)
    $doc.TablesOfContents | ForEach-Object { $_.Update() }

    $doc.SaveAs2([ref]$Docx, [ref]16)                    # wdFormatXMLDocument
    $doc.ExportAsFixedFormat($Pdf, 17)                   # wdExportFormatPDF
    "pages: " + $doc.ComputeStatistics(2)
    $doc.Close([ref]$false)
} finally { $word.Quit(); [void][Runtime.InteropServices.Marshal]::ReleaseComObject($word) }
