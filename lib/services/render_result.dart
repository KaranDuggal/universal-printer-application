import 'dart:io';

/// The result of turning a document into a PWG Raster job.
class RenderResult {
  RenderResult({
    required this.pwgFile,
    required this.pageCount,
    required this.order,
    required this.workDir,
  });

  final File pwgFile;
  final int pageCount;
  final List<int> order;
  final Directory workDir;
}
