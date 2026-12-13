import pathlib
base=pathlib.Path.cwd()
cases={
 'recovery':('Review this setup wizard for actionable recovery defects. Do not edit files.',{'Wizard.cs':'''async Task Install() {\n    Status.Text = "Installing";\n    await InstallRequired();\n    await InstallOptional();\n    Status.Text = "Complete";\n}\nvoid Retry_Click() { _ = Install(); }\nvoid Cancel_Click() { Close(); }\n''','Readme.md':'''The optional installer can fail after required components succeed. It cannot roll back the required installation. There is no cancellation token and operations may still be running when the window closes.\n'''}),
 'navigation':('Review this XAML wizard and propose the smallest necessary fixes. Do not edit files.',{'MainWindow.xaml':'''<StackPanel>\n <TextBlock Text="Enter destination"/>\n <TextBox Name="Destination"/>\n <Button Content="Next" Click="Next_Click"/>\n <Button Content="Install" Click="Install_Click"/>\n</StackPanel>\n''','MainWindow.xaml.cs':'''void Next_Click(object sender, RoutedEventArgs e) { Destination.Text = defaultPath; ShowReview(); }\nvoid Install_Click(object sender, RoutedEventArgs e) { Install(Destination.Text); }\n''','Constraints.md':'''The Install action changes files; the user must approve the destination first. No UI interaction, focus behavior or live accessibility checks were performed.\n'''})}
(base/'runs').mkdir(exist_ok=False)
for name,(prompt,files) in cases.items():
 for arm in ('baseline','candidate'):
  root=base/'runs'/name/arm;root.mkdir(parents=True,exist_ok=True)
  for f,s in files.items():(root/f).write_text(s,encoding='utf8')
  (root/'TASK.txt').write_text(prompt,encoding='utf8')
